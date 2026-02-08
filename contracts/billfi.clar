;; BillFi - Invoice Financing Marketplace Smart Contract
;; A decentralized platform for SMEs to sell invoices for immediate liquidity

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-invalid-period (err u105))
(define-constant err-insufficient-funds (err u106))
(define-constant err-invoice-not-available (err u107))
(define-constant err-bid-too-low (err u108))
(define-constant err-contract-paused (err u109))
(define-constant err-already-paid (err u110))
(define-constant err-not-due (err u111))
(define-constant err-bid-not-found (err u112))
(define-constant err-invalid-status (err u113))

;; Configuration constants
(define-constant min-invoice-amount u1000000) ;; 1,000 STX in microSTX
(define-constant max-financing-days u180)
(define-constant platform-fee-basis-points u250) ;; 2.5%
(define-constant basis-points u10000)

;; Invoice statuses
(define-constant status-available u0)
(define-constant status-funded u1)
(define-constant status-paid u2)
(define-constant status-defaulted u3)

;; Data variables
(define-data-var next-invoice-id uint u1)
(define-data-var next-bid-id uint u1)
(define-data-var contract-paused bool false)
(define-data-var total-platform-fees uint u0)

;; Invoice data structure
(define-map invoices 
    uint 
    {
        seller: principal,
        amount: uint,
        debtor-name: (string-ascii 100),
        invoice-reference: (string-ascii 50),
        due-date: uint,
        created-at: uint,
        status: uint,
        winning-bid-id: (optional uint),
        investor: (optional principal),
        funded-amount: uint
    }
)

;; Bid data structure
(define-map bids
    uint
    {
        invoice-id: uint,
        investor: principal,
        amount: uint,
        created-at: uint,
        status: uint ;; 0: active, 1: accepted, 2: withdrawn
    }
)

;; User reputation tracking
(define-map user-reputation
    principal
    {
        total-invoices: uint,
        paid-invoices: uint,
        total-funded: uint,
        reputation-score: uint
    }
)

;; Platform earnings tracking
(define-map platform-earnings
    uint ;; block height
    uint ;; earnings amount
)

;; User balances for withdrawals
(define-map user-balances
    principal
    uint
)

;; Invoice bids tracking
(define-map invoice-bids
    uint ;; invoice-id
    (list 50 uint) ;; list of bid-ids
)

;; Read-only functions

(define-read-only (get-invoice (invoice-id uint))
    (map-get? invoices invoice-id)
)

(define-read-only (get-bid (bid-id uint))
    (map-get? bids bid-id)
)

(define-read-only (get-user-reputation (user principal))
    (default-to 
        {total-invoices: u0, paid-invoices: u0, total-funded: u0, reputation-score: u50}
        (map-get? user-reputation user)
    )
)

(define-read-only (get-user-balance (user principal))
    (default-to u0 (map-get? user-balances user))
)

(define-read-only (get-platform-fees)
    (var-get total-platform-fees)
)

(define-read-only (is-contract-paused)
    (var-get contract-paused)
)

(define-read-only (get-invoice-bids (invoice-id uint))
    (default-to (list) (map-get? invoice-bids invoice-id))
)

(define-read-only (calculate-platform-fee (amount uint))
    (/ (* amount platform-fee-basis-points) basis-points)
)

;; Private functions

(define-private (is-contract-owner)
    (is-eq tx-sender contract-owner)
)

(define-private (add-to-user-balance (user principal) (amount uint))
    (let (
        (current-balance (get-user-balance user))
    )
        (map-set user-balances user (+ current-balance amount))
        (ok true)
    )
)

(define-private (update-user-reputation (user principal) (invoice-paid bool) (amount uint))
    (let (
        (current-rep (get-user-reputation user))
        (new-total (+ (get total-invoices current-rep) u1))
        (new-paid (if invoice-paid (+ (get paid-invoices current-rep) u1) (get paid-invoices current-rep)))
        (new-funded (+ (get total-funded current-rep) amount))
        (new-score (if (> new-total u0) (/ (* new-paid u100) new-total) u0))
    )
        (map-set user-reputation user {
            total-invoices: new-total,
            paid-invoices: new-paid,
            total-funded: new-funded,
            reputation-score: new-score
        })
        (ok true)
    )
)

(define-private (add-bid-to-invoice (invoice-id uint) (bid-id uint))
    (let (
        (current-bids (get-invoice-bids invoice-id))
    )
        (map-set invoice-bids invoice-id (unwrap! (as-max-len? (append current-bids bid-id) u50) (err u999)))
        (ok true)
    )
)

;; Public functions

(define-public (create-invoice (amount uint) (days-until-due uint) (debtor-name (string-ascii 100)) (invoice-reference (string-ascii 50)))
    (let (
        (invoice-id (var-get next-invoice-id))
        (due-date (+ burn-block-height (* days-until-due u144))) ;; Approximate blocks per day
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (>= amount min-invoice-amount) err-invalid-amount)
        (asserts! (<= days-until-due max-financing-days) err-invalid-period)
        (asserts! (> days-until-due u0) err-invalid-period)
        
        (map-set invoices invoice-id {
            seller: tx-sender,
            amount: amount,
            debtor-name: debtor-name,
            invoice-reference: invoice-reference,
            due-date: due-date,
            created-at: burn-block-height,
            status: status-available,
            winning-bid-id: none,
            investor: none,
            funded-amount: u0
        })
        
        (var-set next-invoice-id (+ invoice-id u1))
        (unwrap-panic (update-user-reputation tx-sender false u0))
        (ok invoice-id)
    )
)

(define-public (place-bid (invoice-id uint) (bid-amount uint))
    (let (
        (invoice (unwrap! (get-invoice invoice-id) err-not-found))
        (bid-id (var-get next-bid-id))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq (get status invoice) status-available) err-invoice-not-available)
        (asserts! (< burn-block-height (get due-date invoice)) err-not-due)
        (asserts! (> bid-amount u0) err-invalid-amount)
        (asserts! (<= bid-amount (get amount invoice)) err-bid-too-low)
        
        ;; Transfer bid amount to contract as escrow
        (try! (stx-transfer? bid-amount tx-sender (as-contract tx-sender)))
        
        (map-set bids bid-id {
            invoice-id: invoice-id,
            investor: tx-sender,
            amount: bid-amount,
            created-at: burn-block-height,
            status: u0
        })
        
        (unwrap-panic (add-bid-to-invoice invoice-id bid-id))
        (var-set next-bid-id (+ bid-id u1))
        (ok bid-id)
    )
)

(define-public (accept-bid (invoice-id uint) (bid-id uint))
    (let (
        (invoice (unwrap! (get-invoice invoice-id) err-not-found))
        (bid (unwrap! (get-bid bid-id) err-not-found))
        (platform-fee (calculate-platform-fee (get amount bid)))
        (seller-amount (- (get amount bid) platform-fee))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq (get seller invoice) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status invoice) status-available) err-invalid-status)
        (asserts! (is-eq (get invoice-id bid) invoice-id) err-not-found)
        (asserts! (is-eq (get status bid) u0) err-invalid-status)
        
        ;; Update invoice status
        (map-set invoices invoice-id (merge invoice {
            status: status-funded,
            winning-bid-id: (some bid-id),
            investor: (some (get investor bid)),
            funded-amount: (get amount bid)
        }))
        
        ;; Update bid status
        (map-set bids bid-id (merge bid {status: u1}))
        
        ;; Transfer funds to seller
        (try! (as-contract (stx-transfer? seller-amount tx-sender (get seller invoice))))
        
        ;; Update platform fees
        (var-set total-platform-fees (+ (var-get total-platform-fees) platform-fee))
        
        ;; Update reputation
        (unwrap-panic (update-user-reputation (get seller invoice) false (get amount bid)))
        
        (ok true)
    )
)

(define-public (withdraw-bid (bid-id uint))
    (let (
        (bid (unwrap! (get-bid bid-id) err-not-found))
        (invoice (unwrap! (get-invoice (get invoice-id bid)) err-not-found))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq (get investor bid) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status bid) u0) err-invalid-status)
        (asserts! (is-eq (get status invoice) status-available) err-invoice-not-available)
        
        ;; Update bid status
        (map-set bids bid-id (merge bid {status: u2}))
        
        ;; Return funds to investor
        (try! (as-contract (stx-transfer? (get amount bid) tx-sender (get investor bid))))
        
        (ok true)
    )
)

(define-public (mark-invoice-paid (invoice-id uint))
    (let (
        (invoice (unwrap! (get-invoice invoice-id) err-not-found))
        (winning-bid-id (unwrap! (get winning-bid-id invoice) err-not-found))
        (bid (unwrap! (get-bid winning-bid-id) err-not-found))
        (investor (unwrap! (get investor invoice) err-not-found))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-eq (get seller invoice) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status invoice) status-funded) err-invalid-status)
        
        ;; Update invoice status
        (map-set invoices invoice-id (merge invoice {status: status-paid}))
        
        ;; Add original invoice amount to investor balance for withdrawal
        (unwrap-panic (add-to-user-balance investor (get amount invoice)))
        
        ;; Update seller reputation
        (unwrap-panic (update-user-reputation (get seller invoice) true (get amount invoice)))
        
        (ok true)
    )
)

(define-public (withdraw-funds)
    (let (
        (balance (get-user-balance tx-sender))
    )
        (asserts! (> balance u0) err-insufficient-funds)
        
        ;; Reset user balance
        (map-set user-balances tx-sender u0)
        
        ;; Transfer funds
        (try! (as-contract (stx-transfer? balance tx-sender tx-sender)))
        
        (ok balance)
    )
)

;; Admin functions

(define-public (pause-contract)
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

(define-public (unpause-contract)
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)

(define-public (withdraw-platform-fees)
    (let (
        (fees (var-get total-platform-fees))
    )
        (asserts! (is-contract-owner) err-owner-only)
        (asserts! (> fees u0) err-insufficient-funds)
        
        (var-set total-platform-fees u0)
        (try! (as-contract (stx-transfer? fees tx-sender contract-owner)))
        
        (ok fees)
    )
)

