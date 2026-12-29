#| -*- mode: lisp; indent-tabs-mode: nil -*-
exec sbcl --noinform --non-interactive --load "$0" --eval '(difference-engine:main)' -- "$@"
|#

;;;; Calculate polynomials iteratively using only addition operations and fixed
;;;; memory. Essentially Babbage's difference engine algorithm.
;;;; Rediscovered by the authors over a coffee at CCC 2023.
;;;;
;;;; Common Lisp (CLOS) implementation modeled after
;;;; iterative-polynomial-sampler.cc and iterative-polynomial-sampler.rs.
;;;;
;;;; Run directly as a standalone script:
;;;;   ./iterative-polynomial-sampler.lisp > poly.data && ./plot-poly.gp
;;;;
;;;; Or load into a REPL to experiment interactively:
;;;;   (load "iterative-polynomial-sampler.lisp")
;;;;   (difference-engine:main :register-type '(:fixed-point :fraction-bits 32 :total-bits 64))

(defpackage #:difference-engine
  (:use #:cl)
  (:export #:*hires-type*
           #:*register-type*
           #:convert-to-hires
           #:resolve-register-type
           #:from-hires
           #:register-add
           #:to-hires
           #:register-type-description
           #:fixed-point-type
           #:fp-fraction-bits
           #:fp-total-bits
           #:fp-scale
           #:make-fixed-point-type
           #:fixed-point
           #:fp-raw
           #:fp-type
           #:polynomial
           #:polynomial-coefficients
           #:polynomial-hires-type
           #:polynomial-degree
           #:make-polynomial
           #:evaluate
           #:iterative-polynomial-sampler
           #:sampler-registers
           #:sampler-register-type
           #:make-sampler
           #:next-sample
           #:main))

(in-package #:difference-engine)

;;; ============================================================================
;;; Configuration — Experiment With Numeric Types Here
;;; ============================================================================

;; High-resolution type used for polynomial evaluation and one-time initial
;; finite-difference preparation:
;;   'double-float  - 64-bit IEEE 754 float (matches C++ double / Rust f64)
;;   'rational      - exact arbitrary-precision Common Lisp rationals
;;   'single-float  - 32-bit IEEE 754 float
(defparameter *hires-type* 'double-float)

;; Low-resolution register representation used during iterative sampling
;; (only needs to support addition):
;;   'single-float                                     - 32-bit IEEE 754 float
;;   'double-float                                     - 64-bit IEEE 754 float
;;   'rational                                         - exact rationals (zero drift!)
;;   '(:fixed-point :fraction-bits 32 :total-bits 64)  - Q32.32 signed 64-bit fixed-point
;;   '(:fixed-point :fraction-bits 16 :total-bits 32)  - Q16.16 signed 32-bit fixed-point
;;   '(:fixed-point :fraction-bits 32 :total-bits nil) - arbitrary-width fixed-point
(defparameter *register-type* 'single-float)

;;; ============================================================================
;;; Numeric Protocols (Hi-Res and Register Representations)
;;; ============================================================================
;;;
;;; The iterative sampler only requires a register representation to support:
;;;   - `resolve-register-type`     : normalize a type spec / descriptor
;;;   - `from-hires`                : convert a high-res real into a register value
;;;   - `register-add`              : add two register values (ONLY runtime op)
;;;   - `to-hires`                  : convert a register value back to a CL real
;;;   - `register-type-description` : human-readable name for diagnostics

(defgeneric convert-to-hires (hires-type value)
  (:documentation "Convert real VALUE into HIRES-TYPE (e.g. 'double-float, 'rational)."))

(defgeneric resolve-register-type (spec)
  (:documentation "Normalize register type SPEC into a symbol or type descriptor object."))

(defgeneric from-hires (register-type value)
  (:documentation "Convert a high-resolution real VALUE into REGISTER-TYPE."))

(defgeneric register-add (a b)
  (:documentation "Add two register values A and B, returning a register value."))

(defgeneric to-hires (value)
  (:documentation "Convert register VALUE to a CL real for error comparison and output."))

(defgeneric register-type-description (register-type)
  (:documentation "Return a human-readable description of REGISTER-TYPE."))

;;; --- Built-in Common Lisp Numeric Implementations ---------------------------

(defmethod convert-to-hires ((hires-type (eql 'double-float)) (value real))
  (coerce value 'double-float))

(defmethod convert-to-hires ((hires-type (eql 'single-float)) (value real))
  (coerce value 'single-float))

(defmethod convert-to-hires ((hires-type (eql 'rational)) (value rational))
  value)

(defmethod convert-to-hires ((hires-type (eql 'rational)) (value float))
  (rational value))

(defmethod convert-to-hires ((hires-type symbol) (value real))
  (coerce value hires-type))

(defmethod resolve-register-type ((spec symbol))
  spec)

(defmethod from-hires ((register-type (eql 'single-float)) (value real))
  (coerce value 'single-float))

(defmethod from-hires ((register-type (eql 'double-float)) (value real))
  (coerce value 'double-float))

(defmethod from-hires ((register-type (eql 'rational)) (value rational))
  value)

(defmethod from-hires ((register-type (eql 'rational)) (value float))
  (rational value))

(defmethod from-hires ((register-type symbol) (value real))
  (coerce value register-type))

(defmethod register-add ((a real) (b real))
  (+ a b))

(defmethod to-hires ((value float))
  (coerce value 'double-float))

(defmethod to-hires ((value rational))
  value)

(defmethod register-type-description ((register-type (eql 'single-float)))
  "single-float (32-bit IEEE 754)")

(defmethod register-type-description ((register-type (eql 'double-float)))
  "double-float (64-bit IEEE 754)")

(defmethod register-type-description ((register-type (eql 'rational)))
  "rational (exact arbitrary-precision)")

(defmethod register-type-description ((register-type symbol))
  (string-downcase (symbol-name register-type)))

;;; --- Fixed-Point CLOS Implementation ----------------------------------------
;;;
;;; Mirrors cnl::scaled_integer<int64_t, cnl::power<-FRACTION_BITS>> in C++ and
;;; fixed-width signed integer registers in XLS. When TOTAL-BITS is non-NIL,
;;; additions wrap in signed two's-complement arithmetic; when NIL, arbitrary-
;;; precision Common Lisp integers are used.

(defclass fixed-point-type ()
  ((fraction-bits :initarg :fraction-bits
                  :reader fp-fraction-bits
                  :type (integer 0 *))
   (total-bits    :initarg :total-bits
                  :initform 64
                  :reader fp-total-bits
                  :type (or null (integer 2 *)))
   (scale         :reader fp-scale
                  :type (integer 1 *)))
  (:documentation
   "Descriptor for a binary fixed-point representation with FRACTION-BITS
fractional bits and optional TOTAL-BITS signed two's-complement width."))

(defmethod initialize-instance :after ((fp-type fixed-point-type) &key)
  (let ((frac (fp-fraction-bits fp-type))
        (total (fp-total-bits fp-type)))
    (assert (and (integerp frac) (>= frac 0)) (frac)
            "FRACTION-BITS must be a non-negative integer, got ~S." frac)
    (when total
      (assert (and (integerp total) (> total frac)) (total)
              "TOTAL-BITS (~S) must be greater than FRACTION-BITS (~S)." total frac))
    (setf (slot-value fp-type 'scale) (ash 1 frac))))

(defun make-fixed-point-type (&key (fraction-bits 32) (total-bits 64))
  "Construct a FIXED-POINT-TYPE descriptor."
  (make-instance 'fixed-point-type
                 :fraction-bits fraction-bits
                 :total-bits total-bits))

(defclass fixed-point ()
  ((raw     :initarg :raw
            :reader fp-raw
            :type integer)
   (fp-type :initarg :fp-type
            :reader fp-type
            :type fixed-point-type))
  (:documentation "A fixed-point register value storing a scaled integer RAW."))

(defun wrap-signed (value bits)
  "Wrap integer VALUE into signed two's-complement range [-2^(BITS-1), 2^(BITS-1)-1]."
  (let* ((modulus (ash 1 bits))
         (masked (logand value (1- modulus)))
         (sign-bit (ash 1 (1- bits))))
    (if (zerop (logand masked sign-bit))
        masked
        (- masked modulus))))

(defun make-fixed-point (fp-type raw)
  (let ((bits (fp-total-bits fp-type)))
    (make-instance 'fixed-point
                   :fp-type fp-type
                   :raw (if bits (wrap-signed raw bits) raw))))

(defmethod resolve-register-type ((spec fixed-point-type))
  spec)

(defmethod resolve-register-type ((spec cons))
  (ecase (first spec)
    (:fixed-point (apply #'make-fixed-point-type (rest spec)))))

(defmethod from-hires ((register-type fixed-point-type) (value real))
  (make-fixed-point register-type
                    (round (* value (fp-scale register-type)))))

(defmethod register-add ((a fixed-point) (b fixed-point))
  (let ((type-a (fp-type a))
        (type-b (fp-type b)))
    (assert (and (= (fp-fraction-bits type-a) (fp-fraction-bits type-b))
                 (eql (fp-total-bits type-a) (fp-total-bits type-b)))
            (a b)
            "Cannot add fixed-point values of different formats: ~A vs ~A."
            (register-type-description type-a)
            (register-type-description type-b))
    (make-fixed-point type-a (+ (fp-raw a) (fp-raw b)))))

(defmethod to-hires ((value fixed-point))
  (/ (fp-raw value) (fp-scale (fp-type value))))

(defmethod register-type-description ((register-type fixed-point-type))
  (let ((frac (fp-fraction-bits register-type))
        (total (fp-total-bits register-type)))
    (if total
        (format nil "fixed-point Q~D.~D (~D-bit signed)" (- total frac) frac total)
        (format nil "fixed-point Q*.~D (arbitrary-width)" frac))))

(defmethod print-object ((fp-type fixed-point-type) stream)
  (print-unreadable-object (fp-type stream :type t)
    (write-string (register-type-description fp-type) stream)))

(defmethod print-object ((value fixed-point) stream)
  (print-unreadable-object (value stream :type t)
    (format stream "~,6F (raw=~D, ~A)"
            (coerce (to-hires value) 'double-float)
            (fp-raw value)
            (register-type-description (fp-type value)))))

;;; ============================================================================
;;; Polynomial Class
;;; ============================================================================

(defclass polynomial ()
  ((coefficients :initarg :coefficients
                 :reader polynomial-coefficients
                 :type simple-vector)
   (hires-type   :initarg :hires-type
                 :initform *hires-type*
                 :reader polynomial-hires-type))
  (:documentation
   "Representation of a polynomial of degree N with coefficients
c0 (constant), c1 (x), c2 (x^2), ..., cN (x^N) stored in HIRES-TYPE."))

(defgeneric polynomial-degree (poly)
  (:documentation "Return the degree N of POLYNOMIAL."))

(defgeneric evaluate (poly x)
  (:documentation "Evaluate POLYNOMIAL at X in POLY's high-resolution type."))

(defun make-polynomial (coefficients &key (hires-type *hires-type*))
  "Construct a POLYNOMIAL from a non-empty sequence of coefficients (c0 ... cN)."
  (let ((len (length coefficients)))
    (assert (> len 0) (coefficients)
            "A polynomial requires at least one coefficient.")
    (let ((vec (make-array len)))
      (dotimes (i len)
        (setf (aref vec i) (convert-to-hires hires-type (elt coefficients i))))
      (make-instance 'polynomial :coefficients vec :hires-type hires-type))))

(defmethod polynomial-degree ((poly polynomial))
  (1- (length (polynomial-coefficients poly))))

(defmethod evaluate ((poly polynomial) (x real))
  (let* ((coeffs (polynomial-coefficients poly))
         (hires-type (polynomial-hires-type poly))
         (x-h (convert-to-hires hires-type x))
         (result (aref coeffs 0)))
    (loop for i from 1 below (length coeffs)
          do (incf result (* (aref coeffs i) (expt x-h i))))
    result))

(defmethod print-object ((poly polynomial) stream)
  (print-unreadable-object (poly stream :type t)
    (format stream "degree=~D type=~A coeffs=~A"
            (polynomial-degree poly)
            (register-type-description (polynomial-hires-type poly))
            (polynomial-coefficients poly))))

;;; ============================================================================
;;; Iterative Polynomial Sampler (Difference Engine)
;;; ============================================================================

(defclass iterative-polynomial-sampler ()
  ((registers :initarg :registers
              :accessor sampler-registers
              :type simple-vector)
   (register-type :initarg :register-type
                  :reader sampler-register-type))
  (:documentation
   "Sequential difference-engine sampler storing N+1 registers.
Each call to NEXT-SAMPLE advances the registers using only REGISTER-ADD
and returns the next sampled value."))

(defgeneric next-sample (sampler)
  (:documentation "Advance SAMPLER by one dx step using only addition and return the new value."))

(defun make-sampler (poly x dx &key (register-type *register-type*))
  "Create an ITERATIVE-POLYNOMIAL-SAMPLER for POLY starting at X with step DX.
Initial finite differences are computed in POLY's high-resolution type and
then converted to REGISTER-TYPE via FROM-HIRES."
  (let* ((resolved-type (resolve-register-type register-type))
         (hires-type (polynomial-hires-type poly))
         (degree (polynomial-degree poly))
         (count (1+ degree))
         (x-h (convert-to-hires hires-type x))
         (dx-h (convert-to-hires hires-type dx))
         (hi-res (make-array count)))
    ;; 1. Fill array with p(x + (i - N - 1) * dx) in high resolution.
    (dotimes (i count)
      (setf (aref hi-res i)
            (evaluate poly (+ x-h (* (- i degree 1) dx-h)))))

    ;; 2. Compute the finite differences in place.
    (dotimes (i degree)
      (dotimes (j (- degree i))
        (setf (aref hi-res j)
              (- (aref hi-res (1+ j)) (aref hi-res j)))))

    ;; 3. Convert high-resolution initial differences into target register type.
    (let ((registers (make-array count)))
      (dotimes (i count)
        (setf (aref registers i)
              (from-hires resolved-type (aref hi-res i))))
      (make-instance 'iterative-polynomial-sampler
                     :registers registers
                     :register-type resolved-type))))

(defmethod next-sample ((sampler iterative-polynomial-sampler))
  (let* ((regs (sampler-registers sampler))
         (degree (1- (length regs))))
    ;; Core iterative addition loop (data dependency length N).
    (dotimes (i degree)
      (setf (aref regs (1+ i))
            (register-add (aref regs (1+ i)) (aref regs i))))
    ;; The last register holds the new polynomial value P(x + dx).
    (aref regs degree)))

(defmethod print-object ((sampler iterative-polynomial-sampler) stream)
  (print-unreadable-object (sampler stream :type t)
    (format stream "type=~A registers=~A"
            (register-type-description (sampler-register-type sampler))
            (sampler-registers sampler))))

;;; ============================================================================
;;; Main Demonstration
;;; ============================================================================

(defun main (&key (hires-type *hires-type*) (register-type *register-type*))
  ;; Exact coefficients for: -7 + 10x - 0.8x^2 + 0.01x^3
  ;; Converted into HIRES-TYPE (remains exact when HIRES-TYPE is 'rational).
  (let* ((resolved-reg (resolve-register-type register-type))
         (coefficients '(-7 10 -4/5 1/100))
         (poly (make-polynomial coefficients :hires-type hires-type))
         (start-x (convert-to-hires hires-type 3))
         (dx (convert-to-hires hires-type 1/10))
         (num-samples 1000)
         (sampler (make-sampler poly start-x dx :register-type resolved-reg)))
    (format *error-output*
            "Register number representation: ~A; hi-res polynomial coefficient type: ~A~%"
            (register-type-description resolved-reg)
            (register-type-description hires-type))
    (format *error-output*
            "~3@A ~5@A~C~12@A~C~12@A~C~13@A~C~A~%"
            "i" "x" #\Tab "iterative" #\Tab "actual" #\Tab "error" #\Tab "err%")
    (handler-case
        (dotimes (i num-samples)
          (let* ((x (+ start-x (* i dx)))
                 (iterative-result (next-sample sampler))
                 (iterative-hires (convert-to-hires hires-type (to-hires iterative-result)))
                 (actual-result (evaluate poly x))
                 (err (- iterative-hires actual-result))
                 (err-percent (* 100.0d0 (/ (coerce err 'double-float)
                                            (coerce actual-result 'double-float)))))
            (format *standard-output*
                    "~3D ~5,1F~C~12,6F~C~12,6F~C~13,6,2,1,,,'eE~C~,5F~%"
                    i (coerce x 'double-float)
                    #\Tab (coerce iterative-hires 'double-float)
                    #\Tab (coerce actual-result 'double-float)
                    #\Tab (coerce err 'double-float)
                    #\Tab err-percent)))
      #+sbcl (sb-int:broken-pipe () nil))))
