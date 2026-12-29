#| -*- mode: lisp; indent-tabs-mode: nil -*-
exec sbcl --noinform --non-interactive --load "$0" --eval '(difference-engine-0:main)' -- "$@"
|#

;;;; Simple Common Lisp implementation of the difference-engine polynomial
;;;; sampler using only DEFSTRUCT and plain functions (no CLOS).
;;;;
;;;; Run directly as a standalone script:
;;;;   ./iterative-polynomial-sampler-0.lisp > poly.data && ./plot-poly.gp
;;;;
;;;; Or load into a REPL:
;;;;   (load "iterative-polynomial-sampler-0.lisp")
;;;;   (difference-engine-0:main :register-type 'double-float)

(defpackage #:difference-engine-0
  (:use #:cl)
  (:export #:*hires-type*
           #:*register-type*
           #:polynomial
           #:make-polynomial
           #:polynomial-coefficients
           #:polynomial-degree
           #:evaluate-polynomial
           #:sampler
           #:make-sampler
           #:sampler-registers
           #:next-sample
           #:main))

(in-package #:difference-engine-0)

;;; ============================================================================
;;; Configuration — Built-in Numeric Types
;;; ============================================================================

;; Choose from built-in Common Lisp real types:
;;   'double-float  - 64-bit IEEE 754 float
;;   'single-float  - 32-bit IEEE 754 float
;;   'rational      - exact arbitrary-precision rationals
(defparameter *hires-type* 'double-float)
(defparameter *register-type* 'single-float)

(defun convert-number (target-type value)
  "Convert real VALUE into built-in CL numeric type TARGET-TYPE."
  (if (eq target-type 'rational)
      (if (floatp value) (rational value) value)
      (coerce value target-type)))

;;; ============================================================================
;;; Polynomial
;;; ============================================================================

(defstruct (polynomial (:constructor %make-polynomial (coefficients hires-type)))
  (coefficients #() :type simple-vector :read-only t)
  (hires-type 'double-float :read-only t))

(defun make-polynomial (coefficients &key (hires-type *hires-type*))
  "Construct a POLYNOMIAL from coefficients (c0 c1 ... cN) in HIRES-TYPE."
  (let ((len (length coefficients)))
    (assert (> len 0) (coefficients)
            "A polynomial requires at least one coefficient.")
    (let ((vec (make-array len)))
      (dotimes (i len)
        (setf (aref vec i) (convert-number hires-type (elt coefficients i))))
      (%make-polynomial vec hires-type))))

(defun polynomial-degree (poly)
  (1- (length (polynomial-coefficients poly))))

(defun evaluate-polynomial (poly x)
  "Evaluate POLYNOMIAL at X in its high-resolution type."
  (let* ((coeffs (polynomial-coefficients poly))
         (x-h (convert-number (polynomial-hires-type poly) x))
         (result (aref coeffs 0)))
    (loop for i from 1 below (length coeffs)
          do (incf result (* (aref coeffs i) (expt x-h i))))
    result))

;;; ============================================================================
;;; Iterative Polynomial Sampler (Difference Engine)
;;; ============================================================================

(defstruct (sampler (:constructor %make-sampler (registers)))
  (registers #() :type simple-vector))

(defun make-sampler (poly x dx &key (register-type *register-type*))
  "Create a SAMPLER for POLY starting at X with step DX in REGISTER-TYPE."
  (let* ((hires-type (polynomial-hires-type poly))
         (degree (polynomial-degree poly))
         (count (1+ degree))
         (x-h (convert-number hires-type x))
         (dx-h (convert-number hires-type dx))
         (hi-res (make-array count)))
    ;; 1. Sample p(x + (i - N - 1) * dx) in high resolution.
    (dotimes (i count)
      (setf (aref hi-res i)
            (evaluate-polynomial poly (+ x-h (* (- i degree 1) dx-h)))))

    ;; 2. Compute finite differences in place.
    (dotimes (i degree)
      (dotimes (j (- degree i))
        (setf (aref hi-res j)
              (- (aref hi-res (1+ j)) (aref hi-res j)))))

    ;; 3. Convert initial differences into target register type.
    (let ((registers (make-array count)))
      (dotimes (i count)
        (setf (aref registers i)
              (convert-number register-type (aref hi-res i))))
      (%make-sampler registers))))

(defun next-sample (sampler)
  "Advance SAMPLER by one dx step using only addition and return the new value."
  (let* ((regs (sampler-registers sampler))
         (degree (1- (length regs))))
    (dotimes (i degree)
      (incf (aref regs (1+ i)) (aref regs i)))
    (aref regs degree)))

;;; ============================================================================
;;; Main Demonstration
;;; ============================================================================

(defun main (&key (hires-type *hires-type*) (register-type *register-type*))
  ;; Exact coefficients for: -7 + 10x - 0.8x^2 + 0.01x^3
  (let* ((coefficients '(-7 10 -4/5 1/100))
         (poly (make-polynomial coefficients :hires-type hires-type))
         (start-x (convert-number hires-type 3))
         (dx (convert-number hires-type 1/10))
         (num-samples 1000)
         (s (make-sampler poly start-x dx :register-type register-type)))
    (format *error-output*
            "Register number representation: ~(~A~); hi-res polynomial coefficient type: ~(~A~)~%"
            register-type hires-type)
    (format *error-output*
            "~3@A ~5@A~C~12@A~C~12@A~C~13@A~C~A~%"
            "i" "x" #\Tab "iterative" #\Tab "actual" #\Tab "error" #\Tab "err%")
    (handler-case
        (dotimes (i num-samples)
          (let* ((x (+ start-x (* i dx)))
                 (iterative-result (next-sample s))
                 (iterative-hires (convert-number hires-type iterative-result))
                 (actual-result (evaluate-polynomial poly x))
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
