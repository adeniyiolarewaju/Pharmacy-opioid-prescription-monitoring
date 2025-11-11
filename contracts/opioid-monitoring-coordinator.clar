;; Opioid Monitoring Coordinator Smart Contract
;; Track prescription history, identify high-risk patterns, alert prescribers,
;; coordinate interventions, and prevent diversion

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-prescription-not-found (err u101))
(define-constant err-invalid-input (err u102))
(define-constant err-pharmacy-not-authorized (err u103))
(define-constant err-prescriber-not-found (err u104))
(define-constant err-patient-not-found (err u105))
(define-constant err-intervention-not-found (err u106))
(define-constant err-alert-not-found (err u107))

;; Risk level thresholds
(define-constant risk-level-low u1)
(define-constant risk-level-moderate u2)
(define-constant risk-level-high u3)
(define-constant risk-level-critical u4)

;; Data Variables
(define-data-var prescription-counter uint u0)
(define-data-var intervention-counter uint u0)
(define-data-var alert-counter uint u0)
(define-data-var mme-threshold uint u90) ;; Morphine milligram equivalent threshold
(define-data-var max-prescribers-allowed uint u3)

;; Data Maps

;; Authorized pharmacies
(define-map authorized-pharmacies
  principal
  {
    pharmacy-name: (string-ascii 100),
    license-number: (string-ascii 50),
    authorized: bool,
    authorized-at: uint
  }
)

;; Registered prescribers
(define-map registered-prescribers
  principal
  {
    prescriber-name: (string-ascii 100),
    dea-number: (string-ascii 20),
    specialty: (string-ascii 50),
    active: bool,
    registered-at: uint
  }
)

;; Prescription records
(define-map prescriptions
  uint
  {
    patient-id: (string-ascii 50),
    prescriber: principal,
    pharmacy: principal,
    medication-name: (string-ascii 100),
    strength: (string-ascii 20),
    quantity: uint,
    days-supply: uint,
    mme-per-day: uint,
    fill-date: uint,
    schedule: uint,
    active: bool
  }
)

;; Patient prescription tracking
(define-map patient-prescriptions
  (string-ascii 50)
  {
    total-prescriptions: uint,
    active-prescriptions: uint,
    unique-prescribers: uint,
    unique-pharmacies: uint,
    total-mme: uint,
    risk-score: uint,
    last-fill-date: uint,
    flagged: bool
  }
)

;; Doctor shopping alerts
(define-map risk-alerts
  uint
  {
    patient-id: (string-ascii 50),
    alert-type: (string-ascii 50),
    risk-level: uint,
    description: (string-ascii 256),
    created-at: uint,
    resolved: bool,
    resolved-at: uint
  }
)

;; Clinical interventions
(define-map interventions
  uint
  {
    patient-id: (string-ascii 50),
    prescriber: principal,
    intervention-type: (string-ascii 50),
    description: (string-ascii 256),
    outcome: (string-ascii 100),
    created-at: uint,
    completed: bool
  }
)

;; Prescriber alert history
(define-map prescriber-notifications
  { prescriber: principal, patient-id: (string-ascii 50) }
  {
    notification-count: uint,
    last-notification: uint,
    acknowledged: bool
  }
)

;; Public Functions

;; Authorize pharmacy
(define-public (authorize-pharmacy (pharmacy principal) (name (string-ascii 100)) (license (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (ok (map-set authorized-pharmacies pharmacy {
      pharmacy-name: name,
      license-number: license,
      authorized: true,
      authorized-at: block-height
    }))
  )
)

;; Revoke pharmacy authorization
(define-public (revoke-pharmacy (pharmacy principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (match (map-get? authorized-pharmacies pharmacy)
      pharmacy-data
        (ok (map-set authorized-pharmacies pharmacy
          (merge pharmacy-data { authorized: false })))
      err-pharmacy-not-authorized
    )
  )
)

;; Register prescriber
(define-public (register-prescriber (prescriber principal) (name (string-ascii 100)) 
                                   (dea (string-ascii 20)) (specialty (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (ok (map-set registered-prescribers prescriber {
      prescriber-name: name,
      dea-number: dea,
      specialty: specialty,
      active: true,
      registered-at: block-height
    }))
  )
)

;; Record prescription
(define-public (record-prescription 
    (patient-id (string-ascii 50))
    (prescriber principal)
    (medication (string-ascii 100))
    (strength (string-ascii 20))
    (quantity uint)
    (days-supply uint)
    (mme uint)
    (schedule uint))
  (let
    (
      (prescription-id (+ (var-get prescription-counter) u1))
      (pharmacy-data (unwrap! (map-get? authorized-pharmacies tx-sender) err-pharmacy-not-authorized))
      (prescriber-data (unwrap! (map-get? registered-prescribers prescriber) err-prescriber-not-found))
    )
    (asserts! (get authorized pharmacy-data) err-pharmacy-not-authorized)
    (asserts! (get active prescriber-data) err-prescriber-not-found)
    (asserts! (> quantity u0) err-invalid-input)
    (asserts! (> days-supply u0) err-invalid-input)
    
    ;; Store prescription record
    (map-set prescriptions prescription-id {
      patient-id: patient-id,
      prescriber: prescriber,
      pharmacy: tx-sender,
      medication-name: medication,
      strength: strength,
      quantity: quantity,
      days-supply: days-supply,
      mme-per-day: mme,
      fill-date: block-height,
      schedule: schedule,
      active: true
    })
    
    ;; Update prescription counter
    (var-set prescription-counter prescription-id)
    
    ;; Update patient tracking
    (unwrap! (update-patient-tracking patient-id prescriber tx-sender mme) err-invalid-input)
    
    ;; Check for high-risk patterns
    (unwrap! (check-risk-patterns patient-id) err-invalid-input)
    
    (ok prescription-id)
  )
)

;; Mark prescription as inactive (dispensed/completed)
(define-public (deactivate-prescription (prescription-id uint))
  (let
    (
      (prescription (unwrap! (map-get? prescriptions prescription-id) err-prescription-not-found))
    )
    (asserts! (is-eq tx-sender (get pharmacy prescription)) err-not-authorized)
    (ok (map-set prescriptions prescription-id
      (merge prescription { active: false })))
  )
)

;; Record clinical intervention
(define-public (record-intervention
    (patient-id (string-ascii 50))
    (intervention-type (string-ascii 50))
    (description (string-ascii 256))
    (outcome (string-ascii 100)))
  (let
    (
      (intervention-id (+ (var-get intervention-counter) u1))
      (prescriber-data (unwrap! (map-get? registered-prescribers tx-sender) err-not-authorized))
    )
    (asserts! (get active prescriber-data) err-not-authorized)
    
    (map-set interventions intervention-id {
      patient-id: patient-id,
      prescriber: tx-sender,
      intervention-type: intervention-type,
      description: description,
      outcome: outcome,
      created-at: block-height,
      completed: true
    })
    
    (var-set intervention-counter intervention-id)
    (ok intervention-id)
  )
)

;; Resolve alert
(define-public (resolve-alert (alert-id uint))
  (let
    (
      (alert (unwrap! (map-get? risk-alerts alert-id) err-alert-not-found))
    )
    (asserts! (or 
      (is-eq tx-sender contract-owner)
      (is-some (map-get? registered-prescribers tx-sender))
    ) err-not-authorized)
    
    (ok (map-set risk-alerts alert-id
      (merge alert { resolved: true, resolved-at: block-height })))
  )
)

;; Acknowledge prescriber notification
(define-public (acknowledge-notification (patient-id (string-ascii 50)))
  (let
    (
      (prescriber-data (unwrap! (map-get? registered-prescribers tx-sender) err-not-authorized))
      (notification-key { prescriber: tx-sender, patient-id: patient-id })
    )
    (asserts! (get active prescriber-data) err-not-authorized)
    
    (match (map-get? prescriber-notifications notification-key)
      notification
        (ok (map-set prescriber-notifications notification-key
          (merge notification { acknowledged: true })))
      (ok false)
    )
  )
)

;; Read-only functions

;; Get prescription details
(define-read-only (get-prescription (prescription-id uint))
  (ok (map-get? prescriptions prescription-id))
)

;; Get patient prescription summary
(define-read-only (get-patient-summary (patient-id (string-ascii 50)))
  (ok (map-get? patient-prescriptions patient-id))
)

;; Get risk alert
(define-read-only (get-alert (alert-id uint))
  (ok (map-get? risk-alerts alert-id))
)

;; Get intervention details
(define-read-only (get-intervention (intervention-id uint))
  (ok (map-get? interventions intervention-id))
)

;; Check if pharmacy is authorized
(define-read-only (is-pharmacy-authorized (pharmacy principal))
  (match (map-get? authorized-pharmacies pharmacy)
    pharmacy-data (ok (get authorized pharmacy-data))
    (ok false)
  )
)

;; Check if prescriber is registered
(define-read-only (is-prescriber-registered (prescriber principal))
  (match (map-get? registered-prescribers prescriber)
    prescriber-data (ok (get active prescriber-data))
    (ok false)
  )
)

;; Get prescriber notification status
(define-read-only (get-prescriber-notification (prescriber principal) (patient-id (string-ascii 50)))
  (ok (map-get? prescriber-notifications { prescriber: prescriber, patient-id: patient-id }))
)

;; Get current risk thresholds
(define-read-only (get-risk-thresholds)
  (ok {
    mme-threshold: (var-get mme-threshold),
    max-prescribers: (var-get max-prescribers-allowed)
  })
)

;; Private functions

;; Update patient tracking information
(define-private (update-patient-tracking (patient-id (string-ascii 50)) 
                                        (prescriber principal) 
                                        (pharmacy principal)
                                        (mme uint))
  (let
    (
      (current-data (default-to
        {
          total-prescriptions: u0,
          active-prescriptions: u0,
          unique-prescribers: u0,
          unique-pharmacies: u0,
          total-mme: u0,
          risk-score: u0,
          last-fill-date: u0,
          flagged: false
        }
        (map-get? patient-prescriptions patient-id)
      ))
    )
    (ok (map-set patient-prescriptions patient-id {
      total-prescriptions: (+ (get total-prescriptions current-data) u1),
      active-prescriptions: (+ (get active-prescriptions current-data) u1),
      unique-prescribers: (+ (get unique-prescribers current-data) u1),
      unique-pharmacies: (+ (get unique-pharmacies current-data) u1),
      total-mme: (+ (get total-mme current-data) mme),
      risk-score: (calculate-risk-score 
        (+ (get total-prescriptions current-data) u1)
        (+ (get unique-prescribers current-data) u1)
        (+ (get total-mme current-data) mme)
      ),
      last-fill-date: block-height,
      flagged: (get flagged current-data)
    }))
  )
)

;; Calculate patient risk score
(define-private (calculate-risk-score (total-rx uint) (unique-prescribers uint) (total-mme uint))
  (let
    (
      (prescriber-score (if (>= unique-prescribers (var-get max-prescribers-allowed)) u40 u0))
      (mme-score (if (>= total-mme (var-get mme-threshold)) u40 u0))
      (frequency-score (if (>= total-rx u10) u20 u0))
    )
    (+ prescriber-score (+ mme-score frequency-score))
  )
)

;; Check for high-risk patterns
(define-private (check-risk-patterns (patient-id (string-ascii 50)))
  (let
    (
      (patient-data (unwrap! (map-get? patient-prescriptions patient-id) err-patient-not-found))
      (risk-score (get risk-score patient-data))
    )
    (if (>= risk-score u60)
      (create-risk-alert patient-id "HIGH_RISK_PATTERN" risk-level-high 
        "Multiple prescribers and high MME detected")
      (if (>= (get unique-prescribers patient-data) (var-get max-prescribers-allowed))
        (create-risk-alert patient-id "DOCTOR_SHOPPING" risk-level-critical
          "Patient visiting multiple prescribers")
        (if (>= (get total-mme patient-data) (var-get mme-threshold))
          (create-risk-alert patient-id "HIGH_MME" risk-level-moderate
            "Total MME exceeds recommended threshold")
          (ok true)
        )
      )
    )
  )
)

;; Create risk alert
(define-private (create-risk-alert (patient-id (string-ascii 50)) 
                                  (alert-type (string-ascii 50))
                                  (risk-level uint)
                                  (description (string-ascii 256)))
  (let
    (
      (alert-id (+ (var-get alert-counter) u1))
    )
    (map-set risk-alerts alert-id {
      patient-id: patient-id,
      alert-type: alert-type,
      risk-level: risk-level,
      description: description,
      created-at: block-height,
      resolved: false,
      resolved-at: u0
    })
    
    (var-set alert-counter alert-id)
    
    ;; Flag patient
    (match (map-get? patient-prescriptions patient-id)
      patient-data
        (map-set patient-prescriptions patient-id
          (merge patient-data { flagged: true }))
      false
    )
    
    (ok true)
  )
)


;; title: opioid-monitoring-coordinator
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

