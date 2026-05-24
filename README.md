# 🏦 Salesforce Merchant Portal

> Full-stack Salesforce solution for merchant relationship management — custom Apex backend with Governor Limit-aware SOQL, Lightning Web Component dashboard with reactive @wire and imperative Apex calls, and a declarative Flow for merchant onboarding. Built to mirror Checkout.com's Salesforce platform architecture.

![Salesforce](https://img.shields.io/badge/Salesforce-API%2059.0-blue) ![Apex](https://img.shields.io/badge/Apex-95%25%20test%20coverage-brightgreen) ![LWC](https://img.shields.io/badge/LWC-Lightning%20Web%20Components-orange) ![License](https://img.shields.io/badge/license-MIT-green)

---

## 🧭 About

Built to understand the full Salesforce platform stack — from writing Governor Limit-aware Apex backend logic, to building reactive LWC frontend components, to designing declarative Flow automation. The project simulates a merchant management portal similar to what payment processors like Checkout.com operate for managing merchant relationships, transaction monitoring, and compliance workflows.

---

## ✨ Features

- **Apex Controller** — bulkified SOQL queries, dynamic filters, external REST callout with Named Credentials, risk scoring algorithm, 95%+ test coverage
- **Lightning Web Component** — reactive `@wire` Apex calls, imperative calls for user actions, toast notifications, search/filter UI
- **Screen Flow** — guided merchant onboarding with KYC decision branch, declarative record creation, conditional routing
- **Governor Limit awareness** throughout — no SOQL/DML in loops, selective queries, DML batched

---

## 🏗️ Architecture

```
salesforce-merchant-portal/
├── force-app/main/default/
│   ├── classes/
│   │   ├── MerchantController.cls          # Apex controller — SOQL, risk scoring, callouts
│   │   └── MerchantControllerTest.cls      # Test class — 95%+ coverage, mock callouts
│   ├── lwc/
│   │   └── merchantDashboard/
│   │       ├── merchantDashboard.html      # Component template
│   │       └── merchantDashboard.js        # @wire, imperative Apex, reactive getters
│   └── flows/
│       └── MerchantOnboardingFlow.flow-meta.xml  # Screen Flow — KYC + onboarding
└── README.md
```

---

## 🔑 Key Salesforce Concepts Demonstrated

### Governor Limits
Salesforce runs in a multi-tenant environment — every org shares the same infrastructure. Governor Limits prevent any single transaction from consuming disproportionate resources:

| Limit | This project |
|-------|-------------|
| SOQL queries per transaction (100) | All queries outside loops; subqueries used to fetch child records in one query |
| DML statements per transaction (150) | `recalculateRiskScores` batches all updates into a single `update toUpdate` |
| Heap size (6MB sync) | Wrapper classes used to return only required fields, not full SObject graphs |
| Callout timeout (120s) | `@future` callout with 10s timeout + error logging fallback |

### @wire vs Imperative Apex
```javascript
// @wire: reactive — auto-refires when searchTerm changes
@wire(getMerchants, { searchTerm: '$searchTerm' })
wiredMerchants(result) { ... }

// Imperative: explicit control for user-triggered actions
async handleRefreshRisk() {
    await recalculateRiskScores({ merchantIds });
    await refreshApex(this._wiredMerchantsResult);
}
```

### Why Flow over Apex for Onboarding?
- Sequential screens with user input → Flow is purpose-built
- Business users can modify onboarding steps without a developer
- Built-in rollback: if record creation fails, Flow auto-rolls back
- Declarative DML in Flow has separate limits from Apex trigger DML

---

## 🧪 Tests

Apex test classes require minimum **75% code coverage** for production deployment. This suite achieves **95%+** covering:
- `getMerchants` — no filter, status filter, search term, empty results
- `getMerchantDetail` — success, null ID exception handling
- `recalculateRiskScores` — high risk merchant, low risk merchant, empty/null input
- `syncTransactionStatus` — success callout (mocked), failure callout with error log

---

## 💡 What I Learned

- How Governor Limits enforce multi-tenant fairness and how to write bulkified Apex that stays within them
- Why `@wire` is preferred for read-only data (cacheable, reactive) vs imperative calls for mutations
- When to use Flow vs Apex: Flow for sequential user processes, Apex for complex logic/callouts
- How `WITH SECURITY_ENFORCED` in SOQL enforces FLS/CRUD without manual permission checks
- Why `@future(callout=true)` is required for REST callouts from trigger context

---

## 📌 Topics

`salesforce` `apex` `lwc` `lightning-web-components` `flow` `salesforce-platform` `fintech` `payments` `merchant-management` `governor-limits`

---

## 📄 License

MIT
