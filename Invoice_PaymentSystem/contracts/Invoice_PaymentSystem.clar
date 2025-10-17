;; Invoice Payment System Smart Contract using Clarinet

;; ============== CONSTANTS ==============
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u1))
(define-constant ERR-INVOICE-NOT-FOUND (err u2))
(define-constant ERR-ALREADY-PAID (err u3))
(define-constant ERR-INSUFFICIENT-AMOUNT (err u4))
(define-constant ERR-INVALID-INPUT (err u5))
(define-constant ERR-PAST-DUE (err u6))

;; ============== DATA STRUCTURES ==============

;; Invoice record structure
(define-map invoices
  { invoice-id: uint }
  {
    vendor: principal,
    amount: uint,
    due-burn-height: uint,
    status: (string-ascii 10),
    description: (string-utf8 256),
    paid-by: (optional principal),
    paid-amount: uint,
    paid-burn-height: (optional uint),
    created-burn-height: uint
  }
)

;; Payment record structure for audit trail
(define-map payments
  { payment-id: uint }
  {
    invoice-id: uint,
    payer: principal,
    amount: uint,
    burn-height: uint
  }
)

;; Counter for invoices and payments
(define-data-var invoice-counter uint u0)
(define-data-var payment-counter uint u0)

;; Burn height tracker (using a sequence number as a fallback height mechanism)
(define-data-var current-height uint u0)

;; ============== PRIVATE FUNCTIONS ==============

;; Increment the height tracker when transactions occur
(define-private (increment-height)
  (var-set current-height (+ (var-get current-height) u1))
)

;; Validate vendor exists
(define-private (is-valid-vendor (vendor principal))
  (not (is-eq vendor tx-sender))
)

;; ============== PUBLIC FUNCTIONS ==============

;; Create a new invoice
(define-public (create-invoice 
  (vendor principal)
  (amount uint)
  (due-in-heights uint)
  (description (string-utf8 256))
)
  (let (
    (invoice-id (+ (var-get invoice-counter) u1))
    (due-height (+ (var-get current-height) due-in-heights))
  )
    (asserts! (> amount u0) ERR-INVALID-INPUT)
    (asserts! (is-valid-vendor vendor) ERR-INVALID-INPUT)
    
    (map-insert invoices
      { invoice-id: invoice-id }
      {
        vendor: vendor,
        amount: amount,
        due-burn-height: due-height,
        status: "pending",
        description: description,
        paid-by: none,
        paid-amount: u0,
        paid-burn-height: none,
        created-burn-height: (var-get current-height)
      }
    )
    
    (var-set invoice-counter invoice-id)
    (increment-height)
    (ok invoice-id)
  )
)

;; Pay an invoice
(define-public (pay-invoice 
  (invoice-id uint)
  (payment-amount uint)
)
  (let (
    (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (payment-id (+ (var-get payment-counter) u1))
  )
    ;; Validate payment
    (asserts! (is-eq (get status invoice) "pending") ERR-ALREADY-PAID)
    (asserts! (>= payment-amount (get amount invoice)) ERR-INSUFFICIENT-AMOUNT)
    (asserts! (<= (var-get current-height) (get due-burn-height invoice)) ERR-PAST-DUE)
    
    ;; Transfer STX (simplified - assumes caller has sufficient balance)
    (try! (stx-transfer? payment-amount tx-sender (get vendor invoice)))
    
    ;; Update invoice
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice 
        {
          status: "paid",
          paid-by: (some tx-sender),
          paid-amount: payment-amount,
          paid-burn-height: (some (var-get current-height))
        }
      )
    )
    
    ;; Record payment
    (map-insert payments
      { payment-id: payment-id }
      {
        invoice-id: invoice-id,
        payer: tx-sender,
        amount: payment-amount,
        burn-height: (var-get current-height)
      }
    )
    
    (var-set payment-counter payment-id)
    (increment-height)
    (ok payment-id)
  )
)

;; Pay partial invoice
(define-public (pay-partial-invoice 
  (invoice-id uint)
  (payment-amount uint)
)
  (let (
    (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (payment-id (+ (var-get payment-counter) u1))
    (new-paid-amount (+ (get paid-amount invoice) payment-amount))
  )
    ;; Validate payment
    (asserts! (is-eq (get status invoice) "pending") ERR-ALREADY-PAID)
    (asserts! (> payment-amount u0) ERR-INVALID-INPUT)
    (asserts! (< new-paid-amount (get amount invoice)) ERR-INSUFFICIENT-AMOUNT)
    (asserts! (<= (var-get current-height) (get due-burn-height invoice)) ERR-PAST-DUE)
    
    ;; Transfer STX
    (try! (stx-transfer? payment-amount tx-sender (get vendor invoice)))
    
    ;; Update invoice with partial payment
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice 
        {
          paid-by: (some tx-sender),
          paid-amount: new-paid-amount,
          paid-burn-height: (some (var-get current-height))
        }
      )
    )
    
    ;; Record payment
    (map-insert payments
      { payment-id: payment-id }
      {
        invoice-id: invoice-id,
        payer: tx-sender,
        amount: payment-amount,
        burn-height: (var-get current-height)
      }
    )
    
    (var-set payment-counter payment-id)
    (increment-height)
    (ok payment-id)
  )
)

;; Mark invoice as overdue (admin function)
(define-public (mark-overdue (invoice-id uint))
  (let (
    (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status invoice) "pending") ERR-ALREADY-PAID)
    
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: "overdue" })
    )
    (increment-height)
    (ok true)
  )
)

;; Cancel invoice
(define-public (cancel-invoice (invoice-id uint))
  (let (
    (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status invoice) "pending") ERR-ALREADY-PAID)
    
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: "cancelled" })
    )
    (increment-height)
    (ok true)
  )
)

;; ============== READ-ONLY FUNCTIONS ==============

;; Get invoice details
(define-read-only (get-invoice (invoice-id uint))
  (map-get? invoices { invoice-id: invoice-id })
)

;; Get payment details
(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

;; Check if invoice is overdue
(define-read-only (is-invoice-overdue (invoice-id uint))
  (let (
    (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
  )
    (ok (> (var-get current-height) (get due-burn-height invoice)))
  )
)

;; Get current height (for testing)
(define-read-only (get-current-height)
  (ok (var-get current-height))
)

;; Get outstanding balance for an invoice
(define-read-only (get-outstanding-balance (invoice-id uint))
  (let (
    (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) ERR-INVOICE-NOT-FOUND))
    (outstanding (- (get amount invoice) (get paid-amount invoice)))
  )
    (ok outstanding)
  )
)

;; Get total invoices count
(define-read-only (get-invoice-count)
  (ok (var-get invoice-counter))
)

;; Get total payments count
(define-read-only (get-payment-count)
  (ok (var-get payment-counter))
)