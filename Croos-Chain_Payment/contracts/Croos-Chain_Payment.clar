;; Update timestamp (to be called by authorized bridges or owner)
(define-public (update-timestamp (new-timestamp uint))
  (begin
    (asserts! (or (is-authorized-bridge tx-sender) (is-eq tx-sender CONTRACT-OWNER)) ERR-UNAUTHORIZED)
    (var-set current-timestamp new-timestamp)
    (ok true)
  )
)

;; Get current timestamp
(define-read-only (get-current-timestamp)
  (var-get current-timestamp)
)

;; Set expiration period (owner only)
(define-public (set-expiration-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set expiration-period new-period)
    (ok true)
  )
);; Cross-Chain Payment Gateway Smart Contract
;; Enables secure payments across different blockchain networks

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-PAYMENT-NOT-FOUND (err u102))
(define-constant ERR-PAYMENT-ALREADY-COMPLETED (err u103))
(define-constant ERR-PAYMENT-EXPIRED (err u104))
(define-constant ERR-INSUFFICIENT-BALANCE (err u105))
(define-constant ERR-INVALID-CHAIN (err u106))
(define-constant ERR-BRIDGE-NOT-AUTHORIZED (err u107))

;; Data Variables
(define-data-var payment-counter uint u0)
(define-data-var bridge-fee uint u1000) ;; 0.1% fee in basis points
(define-data-var min-payment-amount uint u1000000) ;; 1 STX minimum

;; Supported Chain IDs
(define-constant CHAIN-BITCOIN u1)
(define-constant CHAIN-ETHEREUM u2)
(define-constant CHAIN-POLYGON u3)
(define-constant CHAIN-BSC u4)
(define-constant CHAIN-STACKS u5)

;; Payment Status
(define-constant STATUS-PENDING u0)
(define-constant STATUS-COMPLETED u1)
(define-constant STATUS-CANCELLED u2)
(define-constant STATUS-EXPIRED u3)

;; Data Maps
(define-map payments
  uint
  {
    sender: principal,
    recipient: (buff 64), ;; Cross-chain address
    amount: uint,
    source-chain: uint,
    target-chain: uint,
    status: uint,
    created-at: uint,
    expires-at: uint,
    bridge-hash: (optional (buff 32)),
    fee-amount: uint
  }
)

(define-map authorized-bridges principal bool)
(define-map chain-validators uint principal)
(define-map user-balances principal uint)
(define-map cross-chain-balances (buff 64) uint)

;; Initialize authorized bridges
(map-set authorized-bridges CONTRACT-OWNER true)

;; Read-only functions
(define-read-only (get-payment (payment-id uint))
  (map-get? payments payment-id)
)

(define-read-only (get-payment-counter)
  (var-get payment-counter)
)

(define-read-only (get-bridge-fee)
  (var-get bridge-fee)
)

(define-read-only (get-user-balance (user principal))
  (default-to u0 (map-get? user-balances user))
)

(define-read-only (is-authorized-bridge (bridge principal))
  (default-to false (map-get? authorized-bridges bridge))
)

(define-read-only (get-chain-validator (target-chain-id uint))
  (map-get? chain-validators target-chain-id)
)

(define-read-only (calculate-fee (amount uint))
  (/ (* amount (var-get bridge-fee)) u10000)
)

(define-read-only (is-valid-chain (target-chain-id uint))
  (or (is-eq target-chain-id CHAIN-BITCOIN)
      (or (is-eq target-chain-id CHAIN-ETHEREUM)
          (or (is-eq target-chain-id CHAIN-POLYGON)
              (or (is-eq target-chain-id CHAIN-BSC)
                  (is-eq target-chain-id CHAIN-STACKS)))))
)

;; Data Variables for timestamp tracking
(define-data-var current-timestamp uint u0)
(define-data-var expiration-period uint u86400) ;; 24 hours in seconds

;; Private functions
(define-private (is-payment-expired (payment-data {sender: principal, recipient: (buff 64), amount: uint, source-chain: uint, target-chain: uint, status: uint, created-at: uint, expires-at: uint, bridge-hash: (optional (buff 32)), fee-amount: uint}))
  (> (var-get current-timestamp) (get expires-at payment-data))
)

;; Public functions

;; Deposit funds to the gateway
(define-public (deposit (amount uint))
  (let ((current-balance (get-user-balance tx-sender)))
    (asserts! (>= amount (var-get min-payment-amount)) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set user-balances tx-sender (+ current-balance amount))
    (ok amount)
  )
)

;; Withdraw funds from the gateway
(define-public (withdraw (amount uint))
  (let ((current-balance (get-user-balance tx-sender)))
    (asserts! (>= current-balance amount) ERR-INSUFFICIENT-BALANCE)
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    (map-set user-balances tx-sender (- current-balance amount))
    (ok amount)
  )
)

;; Create a cross-chain payment
(define-public (create-payment (recipient (buff 64)) (amount uint) (target-chain uint))
  (let (
    (payment-id (+ (var-get payment-counter) u1))
    (fee-amount (calculate-fee amount))
    (total-amount (+ amount fee-amount))
    (current-balance (get-user-balance tx-sender))
    (current-time (var-get current-timestamp))
    (expiry-time (+ current-time (var-get expiration-period)))
  )
    (asserts! (>= amount (var-get min-payment-amount)) ERR-INVALID-AMOUNT)
    (asserts! (is-valid-chain target-chain) ERR-INVALID-CHAIN)
    (asserts! (>= current-balance total-amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Deduct amount from user balance
    (map-set user-balances tx-sender (- current-balance total-amount))
    
    ;; Create payment record
    (map-set payments payment-id {
      sender: tx-sender,
      recipient: recipient,
      amount: amount,
      source-chain: CHAIN-STACKS,
      target-chain: target-chain,
      status: STATUS-PENDING,
      created-at: current-time,
      expires-at: expiry-time,
      bridge-hash: none,
      fee-amount: fee-amount
    })
    
    (var-set payment-counter payment-id)
    
    (print {
      event: "payment-created",
      payment-id: payment-id,
      sender: tx-sender,
      recipient: recipient,
      amount: amount,
      target-chain: target-chain,
      fee: fee-amount
    })
    
    (ok payment-id)
  )
)

;; Complete a cross-chain payment (called by authorized bridge)
(define-public (complete-payment (payment-id uint) (bridge-hash (buff 32)))
  (let ((payment-data (unwrap! (map-get? payments payment-id) ERR-PAYMENT-NOT-FOUND)))
    (asserts! (is-authorized-bridge tx-sender) ERR-BRIDGE-NOT-AUTHORIZED)
    (asserts! (is-eq (get status payment-data) STATUS-PENDING) ERR-PAYMENT-ALREADY-COMPLETED)
    (asserts! (not (is-payment-expired payment-data)) ERR-PAYMENT-EXPIRED)
    
    ;; Update payment status
    (map-set payments payment-id (merge payment-data {
      status: STATUS-COMPLETED,
      bridge-hash: (some bridge-hash)
    }))
    
    (print {
      event: "payment-completed",
      payment-id: payment-id,
      bridge-hash: bridge-hash,
      amount: (get amount payment-data),
      recipient: (get recipient payment-data)
    })
    
    (ok true)
  )
)

;; Cancel a payment (by sender or when expired)
(define-public (cancel-payment (payment-id uint))
  (let ((payment-data (unwrap! (map-get? payments payment-id) ERR-PAYMENT-NOT-FOUND)))
    (asserts! 
      (or (is-eq tx-sender (get sender payment-data))
          (is-payment-expired payment-data))
      ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status payment-data) STATUS-PENDING) ERR-PAYMENT-ALREADY-COMPLETED)
    
    ;; Refund amount to sender
    (let (
      (refund-amount (+ (get amount payment-data) (get fee-amount payment-data)))
      (sender-balance (get-user-balance (get sender payment-data)))
    )
      (map-set user-balances (get sender payment-data) (+ sender-balance refund-amount))
    )
    
    ;; Update payment status
    (map-set payments payment-id (merge payment-data {
      status: (if (is-payment-expired payment-data) STATUS-EXPIRED STATUS-CANCELLED)
    }))
    
    (print {
      event: "payment-cancelled",
      payment-id: payment-id,
      refund-amount: (+ (get amount payment-data) (get fee-amount payment-data))
    })
    
    (ok true)
  )
)

;; Process incoming cross-chain payment
(define-public (process-incoming-payment 
  (sender (buff 64)) 
  (recipient principal) 
  (amount uint) 
  (source-chain uint)
  (tx-hash (buff 32)))
  (let (
    (payment-id (+ (var-get payment-counter) u1))
    (fee-amount (calculate-fee amount))
    (net-amount (- amount fee-amount))
    (current-time (var-get current-timestamp))
  )
    (asserts! (is-authorized-bridge tx-sender) ERR-BRIDGE-NOT-AUTHORIZED)
    (asserts! (is-valid-chain source-chain) ERR-INVALID-CHAIN)
    (asserts! (>= amount (var-get min-payment-amount)) ERR-INVALID-AMOUNT)
    
    ;; Credit recipient balance
    (let ((recipient-balance (get-user-balance recipient)))
      (map-set user-balances recipient (+ recipient-balance net-amount))
    )
    
    ;; Record the incoming payment
    (map-set payments payment-id {
      sender: tx-sender, ;; Bridge address as sender for incoming payments
      recipient: (unwrap-panic (as-max-len? (unwrap-panic (to-consensus-buff? recipient)) u64)),
      amount: amount,
      source-chain: source-chain,
      target-chain: CHAIN-STACKS,
      status: STATUS-COMPLETED,
      created-at: current-time,
      expires-at: current-time,
      bridge-hash: (some tx-hash),
      fee-amount: fee-amount
    })
    
    (var-set payment-counter payment-id)
    
    (print {
      event: "incoming-payment-processed",
      payment-id: payment-id,
      sender: sender,
      recipient: recipient,
      amount: net-amount,
      source-chain: source-chain,
      tx-hash: tx-hash
    })
    
    (ok payment-id)
  )
)

;; Admin functions

;; Authorize a bridge
(define-public (authorize-bridge (bridge principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set authorized-bridges bridge true)
    (ok true)
  )
)

;; Revoke bridge authorization
(define-public (revoke-bridge (bridge principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set authorized-bridges bridge false)
    (ok true)
  )
)

;; Set chain validator
(define-public (set-chain-validator (target-chain-id uint) (validator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-valid-chain target-chain-id) ERR-INVALID-CHAIN)
    (map-set chain-validators target-chain-id validator)
    (ok true)
  )
)

;; Update bridge fee
(define-public (set-bridge-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (<= new-fee u1000) ERR-INVALID-AMOUNT) ;; Max 10% fee
    (var-set bridge-fee new-fee)
    (ok true)
  )
)

;; Update minimum payment amount
(define-public (set-min-payment-amount (new-amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set min-payment-amount new-amount)
    (ok true)
  )
)

;; Emergency functions

;; Emergency pause (owner only)
(define-data-var emergency-paused bool false)

(define-public (emergency-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set emergency-paused true)
    (ok true)
  )
)

(define-public (emergency-unpause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set emergency-paused false)
    (ok true)
  )
)

(define-read-only (is-paused)
  (var-get emergency-paused)
)

;; Batch processing for efficiency (simplified without zip)
(define-public (batch-complete-payments (payment-ids (list 10 uint)) (bridge-hashes (list 10 (buff 32))))
  (begin
    (asserts! (is-authorized-bridge tx-sender) ERR-BRIDGE-NOT-AUTHORIZED)
    (asserts! (is-eq (len payment-ids) (len bridge-hashes)) ERR-INVALID-AMOUNT)
    
    (ok (fold process-batch-item 
          payment-ids
          {bridge-hashes: bridge-hashes, index: u0, success-count: u0}))
  )
)

(define-private (process-batch-item 
  (payment-id uint) 
  (acc {bridge-hashes: (list 10 (buff 32)), index: uint, success-count: uint}))
  (let ((bridge-hash (unwrap-panic (element-at (get bridge-hashes acc) (get index acc)))))
    (match (complete-payment payment-id bridge-hash)
      success (merge acc {
        index: (+ (get index acc) u1),
        success-count: (+ (get success-count acc) u1)
      })
      error (merge acc {
        index: (+ (get index acc) u1)
      })
    )
  )
)

;; Get payment statistics (simplified approach without interdependent functions)
(define-read-only (get-payment-stats)
  {
    total-payments: (var-get payment-counter),
    bridge-fee: (var-get bridge-fee),
    min-amount: (var-get min-payment-amount)
  }
)

;; Check if a specific payment belongs to user
(define-read-only (is-user-payment (payment-id uint) (user principal))
  (match (map-get? payments payment-id)
    payment (is-eq (get sender payment) user)
    false
  )
)

;; Get recent payment IDs (last 10 payments)
(define-read-only (get-recent-payment-ids)
  (let ((counter (var-get payment-counter)))
    (if (> counter u10)
      (list (- counter u9) (- counter u8) (- counter u7) (- counter u6) (- counter u5) 
            (- counter u4) (- counter u3) (- counter u2) (- counter u1) counter)
      (get-available-payment-ids counter)
    )
  )
)

(define-private (get-available-payment-ids (max-id uint))
  (if (is-eq max-id u1)
    (list u1)
    (if (is-eq max-id u2)
      (list u1 u2)
      (if (is-eq max-id u3)
        (list u1 u2 u3)
        (if (is-eq max-id u4)
          (list u1 u2 u3 u4)
          (if (is-eq max-id u5)
            (list u1 u2 u3 u4 u5)
            (if (is-eq max-id u6)
              (list u1 u2 u3 u4 u5 u6)
              (if (is-eq max-id u7)
                (list u1 u2 u3 u4 u5 u6 u7)
                (if (is-eq max-id u8)
                  (list u1 u2 u3 u4 u5 u6 u7 u8)
                  (if (is-eq max-id u9)
                    (list u1 u2 u3 u4 u5 u6 u7 u8 u9)
                    (list u1 u2 u3 u4 u5 u6 u7 u8 u9 u10)
                  )
                )
              )
            )
          )
        )
      )
    )
  )
)