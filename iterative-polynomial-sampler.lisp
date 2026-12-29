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
;;;;   (difference-engine:main :register-type 'double-float)

(defpackage #:difference-engine
  (:use #:cl)
  (:export #:register-add
           #:from-hires
           #:to-hires
           #:register-type-description
           #:polynomial
           #:polynomial-coefficients
           #:polynomial-degree
           #:make-polynomial
           #:evaluate
           #:iterative-polynomial-sampler
           #:sampler-registers
           #:sampler-register-type
           #:make-sampler
           #:next-sample
           #:*register-type*
           #:main))

(in-package #:difference-engine)

;;; ============================================================================
;;; Register Numeric Protocol
;;; ============================================================================
;;;
;;; The iterative sampler only requires a register representation to support:
;;;   - `from-hires` : convert a high-resolution number into a register value
;;;   - `register-add` : add two register values (the ONLY runtime operation)
;;;   - `to-hires` : convert a register value back to double-float for reporting
;;;   - `register-type-description` : printable name for diagnostics
;;;
;;; To plug in a custom fixed-point type later (e.g. a CLOS class `fixed-point`
;;; or a parameterized descriptor), implement methods on these four generics:
;;;
;;;   (defclass q32.32 () ((raw :initarg :raw :reader raw :type integer)))
;;;   (defmethod from-hires ((type (eql 'q32.32)) (value real))
;;;     (make-instance 'q32.32 :raw (round (* value (ash 1 32)))))
;;;   (defmethod register-add ((a q32.32) (b q32.32))
;;;     (make-instance 'q32.32 :raw (+ (raw a) (raw b))))
;;;   (defmethod to-hires ((value q32.32))
;;;     (coerce (/ (raw value) (ash 1 32)) 'double-float))
;;;   (defmethod register-type-description ((type (eql 'q32.32))) "q32.32")

(defgeneric from-hires (register-type value)
  (:documentation "Convert a high-resolution real VALUE into REGISTER-TYPE."))

(defgeneric register-add (a b)
  (:documentation "Add two register values A and B, returning a register value."))

(defgeneric to-hires (value)
  (:documentation "Convert register VALUE to a double-float for comparison/output."))

(defgeneric register-type-description (register-type)
  (:documentation "Return a human-readable description of REGISTER-TYPE."))

;;; Built-in numeric implementations (double-float, single-float, and any CL real).

(defmethod from-hires ((register-type (eql 'single-float)) (value real))
  (coerce value 'single-float))

(defmethod from-hires ((register-type (eql 'double-float)) (value real))
  (coerce value 'double-float))

(defmethod from-hires ((register-type symbol) (value real))
  (coerce value register-type))

(defmethod register-add ((a real) (b real))
  (+ a b))

(defmethod to-hires ((value real))
  (coerce value 'double-float))

(defmethod register-type-description ((register-type (eql 'single-float)))
  "single-float (32-bit IEEE 754)")

(defmethod register-type-description ((register-type (eql 'double-float)))
  "double-float (64-bit IEEE 754)")

(defmethod register-type-description ((register-type symbol))
  (string-downcase (symbol-name register-type)))

;;; ============================================================================
;;; Polynomial Class
;;; ============================================================================

(defclass polynomial ()
  ((coefficients :initarg :coefficients
                 :reader polynomial-coefficients
                 :type (simple-array double-float (*))))
  (:documentation
   "Representation of a polynomial of degree N with double-float coefficients
c0 (constant), c1 (x), c2 (x^2), ..., cN (x^N)."))

(defgeneric polynomial-degree (poly)
  (:documentation "Return the degree N of POLYNOMIAL."))

(defgeneric evaluate (poly x)
  (:documentation "Evaluate POLYNOMIAL at X in high resolution (double-float)."))

(defun make-polynomial (coefficients)
  "Construct a POLYNOMIAL from a non-empty sequence of coefficients (c0 ... cN)."
  (let ((len (length coefficients)))
    (assert (> len 0) (coefficients)
            "A polynomial requires at least one coefficient.")
    (let ((vec (make-array len :element-type 'double-float)))
      (dotimes (i len)
        (setf (aref vec i) (coerce (elt coefficients i) 'double-float)))
      (make-instance 'polynomial :coefficients vec))))

(defmethod polynomial-degree ((poly polynomial))
  (1- (length (polynomial-coefficients poly))))

(defmethod evaluate ((poly polynomial) (x real))
  (let* ((coeffs (polynomial-coefficients poly))
         (x-d (coerce x 'double-float))
         (result (aref coeffs 0)))
    (loop for i from 1 below (length coeffs)
          do (incf result (* (aref coeffs i) (expt x-d i))))
    result))

(defmethod print-object ((poly polynomial) stream)
  (print-unreadable-object (poly stream :type t)
    (format stream "degree=~D coeffs=~A"
            (polynomial-degree poly)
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

(defun make-sampler (poly x dx &key (register-type 'single-float))
  "Create an ITERATIVE-POLYNOMIAL-SAMPLER for POLY starting at X with step DX.
Initial finite differences are computed in high-resolution double-float and
then converted to REGISTER-TYPE via FROM-HIRES."
  (let* ((degree (polynomial-degree poly))
         (count (1+ degree))
         (x-d (coerce x 'double-float))
         (dx-d (coerce dx 'double-float))
         (hi-res (make-array count :element-type 'double-float)))
    ;; 1. Fill array with p(x + (i - N - 1) * dx) in high resolution.
    (dotimes (i count)
      (setf (aref hi-res i)
            (evaluate poly (+ x-d (* (- i degree 1) dx-d)))))

    ;; 2. Compute the finite differences in place.
    (dotimes (i degree)
      (dotimes (j (- degree i))
        (setf (aref hi-res j)
              (- (aref hi-res (1+ j)) (aref hi-res j)))))

    ;; 3. Convert high-resolution initial differences into target register type.
    (let ((registers (make-array count)))
      (dotimes (i count)
        (setf (aref registers i)
              (from-hires register-type (aref hi-res i))))
      (make-instance 'iterative-polynomial-sampler
                     :registers registers
                     :register-type register-type))))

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

;; Register representation used by MAIN; switch to 'double-float (or a custom
;; fixed-point type) to compare precision.
(defparameter *register-type* 'single-float)

(defun main (&key (register-type *register-type*))
  ;; Coefficients for our polynomial: c0, x, x^2, x^3
  (let* ((coefficients '(-7.0d0 10.0d0 -0.8d0 0.01d0))
         (poly (make-polynomial coefficients))
         (start-x 3.0d0)
         (dx 0.1d0)
         (num-samples 1000)
         (sampler (make-sampler poly start-x dx :register-type register-type)))
    (format *error-output*
            "Register number representation: ~A; hi-res polynomial coefficient type: double-float~%"
            (register-type-description register-type))
    (format *error-output*
            "~3@A ~5@A~C~12@A~C~12@A~C~13@A~C~A~%"
            "i" "x" #\Tab "iterative" #\Tab "actual" #\Tab "error" #\Tab "err%")
    (handler-case
        (dotimes (i num-samples)
          (let* ((x (+ start-x (* i dx)))
                 (iterative-result (next-sample sampler))
                 (iterative-hires (to-hires iterative-result))
                 (actual-result (evaluate poly x))
                 (err (- iterative-hires actual-result))
                 (err-percent (* 100.0d0 (/ err actual-result))))
            (format *standard-output*
                    "~3D ~5,1F~C~12,6F~C~12,6F~C~13,6,2,1,,,'eE~C~,5F~%"
                    i x
                    #\Tab iterative-hires
                    #\Tab actual-result
                    #\Tab err
                    #\Tab err-percent)))
      #+sbcl (sb-int:broken-pipe () nil))))
