// merchantDashboard.js
/**
 * LWC controller for the Merchant Portal dashboard.
 *
 * Key patterns demonstrated:
 * - @wire: reactive Apex call — re-fires when searchTerm or statusFilter changes
 * - Imperative Apex call: for user-triggered actions that need explicit control
 * - @track vs @api: internal reactive state vs public properties
 * - Error handling with toast notifications (standard UX pattern in Salesforce)
 * - getters for computed/derived values — keeps template logic clean
 */

import { LightningElement, wire, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';

// Apex method imports — each becomes a Promise-returning function
import getMerchants          from '@salesforce/apex/MerchantController.getMerchants';
import getMerchantDetail     from '@salesforce/apex/MerchantController.getMerchantDetail';
import recalculateRiskScores from '@salesforce/apex/MerchantController.recalculateRiskScores';

export default class MerchantDashboard extends LightningElement {

    // ── Reactive state ────────────────────────────────────────────────────────
    @track searchTerm    = '';
    @track statusFilter  = 'All';
    @track showDetail    = false;
    @track selectedMerchant = null;
    @track isRefreshing  = false;
    @track detailLoading = false;

    // Wired result stored for refreshApex
    _wiredMerchantsResult;

    // ── Static options ────────────────────────────────────────────────────────
    statusOptions = [
        { label: 'All',       value: 'All' },
        { label: 'Active',    value: 'Active' },
        { label: 'Suspended', value: 'Suspended' },
        { label: 'Pending',   value: 'Pending' },
    ];

    // ── Wire: reactive merchant data ──────────────────────────────────────────
    /**
     * @wire auto-calls getMerchants whenever searchTerm or statusFilter changes.
     * cacheable=true on the Apex method means Lightning Data Service can cache
     * the response — reduces server calls on repeated identical queries.
     *
     * Destructures { data, error } from the wire result.
     */
    @wire(getMerchants, {
        searchTerm:   '$searchTerm',
        statusFilter: '$statusFilter'
    })
    wiredMerchants(result) {
        this._wiredMerchantsResult = result;  // Store for refreshApex
        const { data, error } = result;

        if (data) {
            this.merchants = data;
            this.error = null;
        } else if (error) {
            this.error = error;
            this.merchants = [];
            this.showToast('Error', 'Failed to load merchants: ' + this.extractError(error), 'error');
        }
    }

    merchants = [];
    error     = null;

    // ── Getters (computed properties) ─────────────────────────────────────────
    get isLoading() {
        return this._wiredMerchantsResult === undefined;
    }

    get hasMerchants() {
        return this.merchants && this.merchants.length > 0;
    }

    get merchantCount() {
        return this.merchants ? this.merchants.length : 0;
    }

    get highRiskCount() {
        if (!this.merchants) return 0;
        return this.merchants.filter(m => m.riskScore >= 5).length;
    }

    get formattedTotalVolume() {
        if (!this.merchants) return '£0';
        const total = this.merchants.reduce((sum, m) => sum + (m.monthlyVolume || 0), 0);
        return new Intl.NumberFormat('en-GB', {
            style: 'currency', currency: 'GBP', maximumFractionDigits: 0
        }).format(total);
    }

    get filteredMerchants() {
        if (!this.merchants) return [];
        return this.merchants.map(m => ({
            ...m,
            riskClass: m.riskScore >= 5 ? 'slds-text-color_error'
                     : m.riskScore >= 3 ? 'slds-text-color_warning'
                     : 'slds-text-color_success'
        }));
    }

    get riskScoreClass() {
        if (!this.selectedMerchant) return '';
        return this.selectedMerchant.riskScore >= 5 ? 'slds-text-color_error'
             : this.selectedMerchant.riskScore >= 3 ? 'slds-text-color_warning'
             : 'slds-text-color_success';
    }

    // ── Event handlers ────────────────────────────────────────────────────────

    handleSearchChange(event) {
        this.searchTerm = event.detail.value;
        // @wire reactive property change triggers automatic re-fetch
    }

    handleStatusChange(event) {
        this.statusFilter = event.detail.value;
    }

    async handleViewDetail(event) {
        const merchantId = event.detail.merchantId;
        this.showDetail    = true;
        this.detailLoading = true;

        try {
            // Imperative call — more control than @wire for user-triggered actions
            this.selectedMerchant = await getMerchantDetail({ merchantId });
        } catch (error) {
            this.showToast('Error', 'Failed to load merchant details', 'error');
            this.showDetail = false;
        } finally {
            this.detailLoading = false;
        }
    }

    closeDetail() {
        this.showDetail     = false;
        this.selectedMerchant = null;
    }

    async handleRefreshRisk() {
        if (!this.merchants || this.merchants.length === 0) return;

        this.isRefreshing = true;
        const merchantIds = this.merchants.map(m => m.id);

        try {
            // Imperative Apex call — async/await pattern
            await recalculateRiskScores({ merchantIds });
            // Refresh the wired data to reflect updated risk scores
            await refreshApex(this._wiredMerchantsResult);
            this.showToast('Success', `Risk scores updated for ${merchantIds.length} merchants`, 'success');
        } catch (error) {
            this.showToast('Error', 'Failed to refresh risk scores: ' + this.extractError(error), 'error');
        } finally {
            this.isRefreshing = false;
        }
    }

    // ── Utility ───────────────────────────────────────────────────────────────

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    extractError(error) {
        if (error?.body?.message) return error.body.message;
        if (error?.message) return error.message;
        return 'Unknown error';
    }
}
