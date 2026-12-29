;;;; -*- mode: lisp; indent-tabs-mode: nil -*-

;;;; Fixed-point binary number representation using CLOS.
;;;;
;;;; Mirrors cnl::scaled_integer<int64_t, cnl::power<-FRACTION_BITS>> in C++ and
;;;; fixed-width signed integer registers in XLS. When TOTAL-BITS is non-NIL,
;;;; values wrap in signed two's-complement arithmetic; when NIL, arbitrary-
;;;; precision Common Lisp integers are used.

(defpackage #:fixed-point
  (:use #:cl)
  (:export #:fixed-point-type
           #:make-fixed-point-type
           #:fp-fraction-bits
           #:fp-total-bits
           #:fp-scale
           #:fixed-point
           #:fp-raw
           #:fp-type
           #:from-real
           #:fp+
           #:to-rational
           #:format-description))

(in-package #:fixed-point)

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
  (:documentation "A fixed-point value storing a scaled integer RAW."))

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

(defgeneric from-real (fp-type value)
  (:documentation "Convert a real number VALUE into a FIXED-POINT of format FP-TYPE."))

(defgeneric fp+ (a b)
  (:documentation "Add two FIXED-POINT values of matching format."))

(defgeneric to-rational (value)
  (:documentation "Return the exact rational value of FIXED-POINT VALUE."))

(defgeneric format-description (fp-type)
  (:documentation "Return a human-readable description of FP-TYPE."))

(defmethod from-real ((fp-type fixed-point-type) (value real))
  (make-fixed-point fp-type (round (* value (fp-scale fp-type)))))

(defmethod fp+ ((a fixed-point) (b fixed-point))
  (let ((type-a (fp-type a))
        (type-b (fp-type b)))
    (assert (and (= (fp-fraction-bits type-a) (fp-fraction-bits type-b))
                 (eql (fp-total-bits type-a) (fp-total-bits type-b)))
            (a b)
            "Cannot add fixed-point values of different formats: ~A vs ~A."
            (format-description type-a)
            (format-description type-b))
    (make-fixed-point type-a (+ (fp-raw a) (fp-raw b)))))

(defmethod to-rational ((value fixed-point))
  (/ (fp-raw value) (fp-scale (fp-type value))))

(defmethod format-description ((fp-type fixed-point-type))
  (let ((frac (fp-fraction-bits fp-type))
        (total (fp-total-bits fp-type)))
    (if total
        (format nil "fixed-point Q~D.~D (~D-bit signed)" (- total frac) frac total)
        (format nil "fixed-point Q*.~D (arbitrary-width)" frac))))

(defmethod print-object ((fp-type fixed-point-type) stream)
  (print-unreadable-object (fp-type stream :type t)
    (write-string (format-description fp-type) stream)))

(defmethod print-object ((value fixed-point) stream)
  (print-unreadable-object (value stream :type t)
    (format stream "~,6F (raw=~D, ~A)"
            (coerce (to-rational value) 'double-float)
            (fp-raw value)
            (format-description (fp-type value)))))
