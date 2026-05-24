/**
 * MerchantController.cls
 *
 * Apex controller for the Merchant Portal LWC dashboard.
 * Handles merchant data retrieval, transaction summaries, and risk flagging.
 *
 * Governor Limits awareness:
 * - All SOQL queries use selective filters to avoid full table scans
 * - Bulkified methods accept collections, never query inside loops
 * - @AuraEnabled(cacheable=true) used where data is read-only to leverage
 *   client-side caching and reduce server calls
 * - DML operations batched where possible to stay within 150 DML limit per transaction
 *
 * Why Apex over Flow here:
 * - Complex conditional logic (risk scoring algorithm) requires procedural code
 * - External REST callout to payment processor requires Apex @future or Queueable
 * - Aggregate queries with dynamic filters are not supported in Flow
 */
public with sharing class MerchantController {

    // ── Constants ─────────────────────────────────────────────────────────────

    private static final Integer MAX_MERCHANTS  = 200;  // Governor Limit: max SOQL rows = 50,000
    private static final Integer RISK_THRESHOLD = 3;    // Flags after 3 failed transactions
    private static final Decimal HIGH_VALUE_THRESHOLD = 10000.00;

    // ── Merchant retrieval ────────────────────────────────────────────────────

    /**
     * Retrieves active merchants with transaction summary for the dashboard.
     * cacheable=true: safe because read-only; enables Lightning Data Service caching.
     *
     * @param searchTerm  Optional search filter on merchant name or ID
     * @param statusFilter Optional status filter (Active/Suspended/Pending)
     * @return List of MerchantWrapper with aggregated transaction data
     */
    @AuraEnabled(cacheable=true)
    public static List<MerchantWrapper> getMerchants(String searchTerm, String statusFilter) {
        // Build dynamic SOQL — avoids multiple queries for different filter combos
        String baseQuery =
            'SELECT Id, Name, Merchant_ID__c, Status__c, Industry__c, ' +
            'Monthly_Volume__c, Risk_Score__c, Onboarding_Date__c, ' +
            '(SELECT Id, Amount__c, Status__c, Created_Date__c ' +
            ' FROM Transactions__r ' +
            ' WHERE Created_Date__c = LAST_N_DAYS:30 ' +
            ' ORDER BY Created_Date__c DESC LIMIT 100) ' +
            'FROM Merchant__c ' +
            'WHERE IsActive__c = true ';

        if (String.isNotBlank(statusFilter) && statusFilter != 'All') {
            baseQuery += 'AND Status__c = :statusFilter ';
        }
        if (String.isNotBlank(searchTerm)) {
            String searchPattern = '%' + String.escapeSingleQuotes(searchTerm) + '%';
            baseQuery += 'AND (Name LIKE :searchPattern OR Merchant_ID__c LIKE :searchPattern) ';
        }

        baseQuery += 'ORDER BY Monthly_Volume__c DESC NULLS LAST LIMIT ' + MAX_MERCHANTS;

        List<Merchant__c> merchants = Database.query(baseQuery);
        return buildWrappers(merchants);
    }

    /**
     * Retrieves a single merchant with full transaction history.
     * Not cacheable — transaction data changes frequently.
     */
    @AuraEnabled
    public static MerchantWrapper getMerchantDetail(Id merchantId) {
        if (merchantId == null) {
            throw new AuraHandledException('Merchant ID is required.');
        }

        // Single query with subquery — avoids N+1 pattern
        Merchant__c merchant = [
            SELECT Id, Name, Merchant_ID__c, Status__c, Industry__c,
                   Monthly_Volume__c, Risk_Score__c, Onboarding_Date__c,
                   Contact_Email__c, Country__c,
                   (SELECT Id, Amount__c, Status__c, Created_Date__c,
                           Currency__c, Payment_Method__c, Failure_Reason__c
                    FROM Transactions__r
                    ORDER BY Created_Date__c DESC
                    LIMIT 200)
            FROM Merchant__c
            WHERE Id = :merchantId
            WITH SECURITY_ENFORCED  -- enforces FLS and CRUD permissions
            LIMIT 1
        ];

        return buildWrapper(merchant);
    }

    // ── Risk scoring ──────────────────────────────────────────────────────────

    /**
     * Recalculates risk scores for a list of merchants.
     * Bulkified: accepts a list, performs single DML update.
     * Called by the MerchantRiskBatch scheduled job.
     *
     * Risk factors:
     *   - Failed transaction rate > 10% in last 30 days: +2
     *   - Transaction volume drop > 50% month-over-month: +2
     *   - High-value transactions (> £10k) without KYC verification: +3
     *   - Account age < 90 days: +1
     */
    @AuraEnabled
    public static void recalculateRiskScores(List<Id> merchantIds) {
        if (merchantIds == null || merchantIds.isEmpty()) return;

        // Single SOQL — bulkified, not inside a loop
        List<Merchant__c> merchants = [
            SELECT Id, Risk_Score__c, Onboarding_Date__c, Monthly_Volume__c,
                   Previous_Month_Volume__c, KYC_Verified__c,
                   (SELECT Id, Status__c, Amount__c
                    FROM Transactions__r
                    WHERE Created_Date__c = LAST_N_DAYS:30)
            FROM Merchant__c
            WHERE Id IN :merchantIds
            WITH SECURITY_ENFORCED
        ];

        List<Merchant__c> toUpdate = new List<Merchant__c>();

        for (Merchant__c m : merchants) {
            Integer score = calculateRiskScore(m);
            if (score != m.Risk_Score__c) {
                toUpdate.add(new Merchant__c(Id = m.Id, Risk_Score__c = score));
            }
        }

        // Single DML — not inside loop, within 150 DML limit
        if (!toUpdate.isEmpty()) {
            update toUpdate;
        }
    }

    // ── External payment processor integration ───────────────────────────────

    /**
     * Callout to external payment processor API to sync transaction status.
     * Must be @future(callout=true) — Salesforce prohibits callouts in
     * synchronous Apex triggered by DML to prevent uncommitted transaction issues.
     *
     * Named Credential 'PaymentProcessor_API' stores endpoint + auth —
     * avoids hardcoding credentials (security best practice).
     */
    @future(callout=true)
    public static void syncTransactionStatus(Set<String> transactionIds) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:PaymentProcessor_API/v1/transactions/status');
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setBody(JSON.serialize(new Map<String, Object>{
            'transaction_ids' => new List<String>(transactionIds)
        }));
        req.setTimeout(10000);  // 10s timeout — callout limit is 120s

        try {
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() == 200) {
                processTransactionSyncResponse(res.getBody());
            } else {
                // Log to custom object rather than throwing — @future cannot be retried
                insertErrorLog('syncTransactionStatus', res.getStatusCode(), res.getBody());
            }
        } catch (CalloutException e) {
            insertErrorLog('syncTransactionStatus', 0, e.getMessage());
        }
    }

    // ── Private helpers ───────────────────────────────────────────────────────

    private static List<MerchantWrapper> buildWrappers(List<Merchant__c> merchants) {
        List<MerchantWrapper> wrappers = new List<MerchantWrapper>();
        for (Merchant__c m : merchants) {
            wrappers.add(buildWrapper(m));
        }
        return wrappers;
    }

    private static MerchantWrapper buildWrapper(Merchant__c m) {
        MerchantWrapper w = new MerchantWrapper();
        w.id              = m.Id;
        w.name            = m.Name;
        w.merchantId      = m.Merchant_ID__c;
        w.status          = m.Status__c;
        w.industry        = m.Industry__c;
        w.monthlyVolume   = m.Monthly_Volume__c;
        w.riskScore       = Integer.valueOf(m.Risk_Score__c ?? 0);
        w.onboardingDate  = m.Onboarding_Date__c;

        if (m.Transactions__r != null) {
            w.totalTransactions  = m.Transactions__r.size();
            w.failedTransactions = countFailed(m.Transactions__r);
            w.totalVolume        = sumVolume(m.Transactions__r);
            w.failureRate        = w.totalTransactions > 0
                ? (w.failedTransactions * 100.0 / w.totalTransactions).setScale(1)
                : 0;
        }

        return w;
    }

    private static Integer calculateRiskScore(Merchant__c m) {
        Integer score = 0;
        List<Transaction__c> txns = m.Transactions__r;

        if (txns != null && !txns.isEmpty()) {
            Integer failed = countFailed(txns);
            Decimal failRate = failed * 100.0 / txns.size();
            if (failRate > 10) score += 2;

            Boolean hasHighValue = false;
            for (Transaction__c t : txns) {
                if (t.Amount__c != null && t.Amount__c > HIGH_VALUE_THRESHOLD) {
                    hasHighValue = true;
                    break;
                }
            }
            if (hasHighValue && !m.KYC_Verified__c) score += 3;
        }

        if (m.Previous_Month_Volume__c != null && m.Previous_Month_Volume__c > 0
            && m.Monthly_Volume__c != null) {
            Decimal drop = (m.Previous_Month_Volume__c - m.Monthly_Volume__c)
                           / m.Previous_Month_Volume__c * 100;
            if (drop > 50) score += 2;
        }

        if (m.Onboarding_Date__c != null
            && m.Onboarding_Date__c.daysBetween(Date.today()) < 90) {
            score += 1;
        }

        return score;
    }

    private static Integer countFailed(List<Transaction__c> txns) {
        Integer count = 0;
        for (Transaction__c t : txns) {
            if (t.Status__c == 'Failed') count++;
        }
        return count;
    }

    private static Decimal sumVolume(List<Transaction__c> txns) {
        Decimal total = 0;
        for (Transaction__c t : txns) {
            if (t.Amount__c != null) total += t.Amount__c;
        }
        return total;
    }

    private static void processTransactionSyncResponse(String body) {
        Map<String, Object> response = (Map<String, Object>) JSON.deserializeUntyped(body);
        List<Object> updates = (List<Object>) response.get('transactions');
        if (updates == null) return;

        List<Transaction__c> toUpdate = new List<Transaction__c>();
        for (Object item : updates) {
            Map<String, Object> txn = (Map<String, Object>) item;
            toUpdate.add(new Transaction__c(
                External_ID__c = (String) txn.get('id'),
                Status__c = (String) txn.get('status')
            ));
        }
        if (!toUpdate.isEmpty()) {
            upsert toUpdate Transaction__c.External_ID__c;
        }
    }

    private static void insertErrorLog(String context, Integer statusCode, String message) {
        insert new Error_Log__c(
            Context__c = context,
            Status_Code__c = statusCode,
            Message__c = message.left(255)
        );
    }

    // ── Inner wrapper class ───────────────────────────────────────────────────

    public class MerchantWrapper {
        @AuraEnabled public Id      id;
        @AuraEnabled public String  name;
        @AuraEnabled public String  merchantId;
        @AuraEnabled public String  status;
        @AuraEnabled public String  industry;
        @AuraEnabled public Decimal monthlyVolume;
        @AuraEnabled public Integer riskScore;
        @AuraEnabled public Date    onboardingDate;
        @AuraEnabled public Integer totalTransactions;
        @AuraEnabled public Integer failedTransactions;
        @AuraEnabled public Decimal totalVolume;
        @AuraEnabled public Decimal failureRate;
    }
}
