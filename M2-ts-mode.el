;;; M2-ts-mode.el --- Tree-sitter support for editing Macaulay2 code -*- lexical-binding: t -*-

;; Copyright (C) 2026 The Macaulay2 Authors

;; Version: 1.26.11
;; Keywords: languages
;; URL: https://github.com/Macaulay2/M2-emacs

;; This file is NOT part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;; This file provides `M2-ts-mode', a major mode for editing Macaulay2
;; source files that uses tree-sitter for syntax highlighting,
;; indentation, Imenu and defun navigation.  It requires Emacs 29.1 or
;; later, built with tree-sitter support, and the Macaulay2 grammar from
;; https://github.com/AlexanderGolys/tree-sitter-macaulay2, which
;; `M-x treesit-install-language-grammar RET macaulay2' installs.
;;
;; `M2-ts-mode' is derived from `M2-mode', so the commands for sending
;; code to a Macaulay2 session, completion and `M2-mode-hook' all carry
;; over.  To use it in place of `M2-mode', add this to your configuration:
;;
;;   (add-to-list 'major-mode-remap-alist '(M2-mode . M2-ts-mode))

;;; Code:

(require 'treesit)
(require 'M2)

(add-to-list 'treesit-language-source-alist
             '(macaulay2 "https://github.com/AlexanderGolys/tree-sitter-macaulay2")
             t)

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;; node types
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defun M2-ts-mode--types-regexp (&rest types)
  "Return a regexp matching exactly the node types TYPES."
  (concat "\\`" (regexp-opt types) "\\'"))

(defconst M2-ts-mode--indent-begin-regexp
  (M2-ts-mode--types-regexp "parenthesized_expression" "sequence" "list"
                            "array" "angle_bar_list" "lambda_expression"
                            "if_statement" "for_loop" "while_loop"
                            "try_statement" "new_statement")
  "Regexp matching the types of nodes whose later lines are indented.
These are the nodes captured as @indent.begin by the grammar's
queries/indents.scm.")

(defconst M2-ts-mode--assignment-regexp
  (M2-ts-mode--types-regexp "assignment" "local_assignment")
  "Regexp matching the types of nodes assigning to a symbol.")

(defconst M2-ts-mode--installation-regexp
  (M2-ts-mode--types-regexp "binary_installation" "prefix_installation"
                            "postfix_installation")
  "Regexp matching the types of method installation nodes.")

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;; font lock
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defun M2-ts-mode--symbol-regexp (regexp)
  "Return a regexp matching a whole symbol that REGEXP matches.
The symbol may be qualified as Core$name."
  (concat "\\`\\(?:Core\\$\\)?\\(?:" regexp "\\)\\'"))

(defconst M2-ts-mode--keywords
  '("if" "then" "else" "for" "while" "do" "list" "from" "to" "in" "when"
    "new" "of" "try" "except" "catch" "throw" "trap" "shield"
    "return" "break" "continue"
    "global" "local" "symbol" "threadVariable" "threadLocal"
    "time" "timing" "elapsedTime" "elapsedTiming" "profile"
    "TEST" "breakpoint" "finish" "step"
    "and" "or" "not" "xor")
  "Macaulay2 keywords, as named by the tree-sitter grammar.")

(defconst M2-ts-mode--brackets '("(" ")" "[" "]" "{" "}" "<|" "|>")
  "Macaulay2 brackets, as named by the tree-sitter grammar.")

;; Port of the grammar's queries/highlights.scm.
(defvar M2-ts-mode--font-lock-settings
  (append
   (treesit-font-lock-rules
    :language 'macaulay2
    :feature 'comment
    '([(line_comment) (block_comment)] @font-lock-comment-face)

    :language 'macaulay2
    :feature 'string
    '([(string_literal) (raw_string_literal)] @font-lock-string-face)

    :language 'macaulay2
    :feature 'escape-sequence
    :override t
    '((escape_sequence) @font-lock-escape-face)

    :language 'macaulay2
    :feature 'definition
    `(;; f = (x, y) -> ...
      ([(assignment left: (symbol) @font-lock-function-name-face
                    right: (lambda_expression))
        (local_assignment left: (symbol) @font-lock-function-name-face
                          right: (lambda_expression))])
      ;; f ZZ := ... and f(ZZ, QQ) := ..., but not Matrix Vector := ...
      ((binary_installation
        left: (binary_expression
               left_operand: (symbol) @font-lock-function-name-face
               operator: "SPACE"))
       (:match ,(M2-ts-mode--symbol-regexp "[a-z].*")
               @font-lock-function-name-face))
      (lambda_expression
       parameters: [(symbol) @font-lock-variable-name-face
                    (_ (symbol) @font-lock-variable-name-face)]))

    :language 'macaulay2
    :feature 'keyword
    `([,@M2-ts-mode--keywords] @font-lock-keyword-face)

    :language 'macaulay2
    :feature 'type
    '((new_statement class: (symbol) @font-lock-type-face)
      (new_statement parent: (symbol) @font-lock-type-face))

    :language 'macaulay2
    :feature 'number
    '([(integer_literal) (float_literal)] @font-lock-number-face)

    :language 'macaulay2
    :feature 'function
    '((binary_expression
       left_operand: (symbol) @font-lock-function-call-face
       operator: "SPACE"))

    :language 'macaulay2
    :feature 'operator
    '((_ operator: _ @font-lock-operator-face))

    :language 'macaulay2
    :feature 'bracket
    `([,@M2-ts-mode--brackets] @font-lock-bracket-face)

    :language 'macaulay2
    :feature 'delimiter
    '(["," ";"] @font-lock-delimiter-face))

   ;; Not from highlights.scm.  The grammar sees every name as a plain
   ;; symbol, so highlights.scm can only recognize the few types and
   ;; constants it lists by name.  M2-symbols.el is generated by running
   ;; Macaulay2 itself, so it knows every type, function and constant
   ;; that Macaulay2 exports, and `M2-mode' highlights the same ones.
   ;; highlights.scm also highlights every symbol as a variable, where
   ;; Emacs modes conventionally highlight only the names assigned to.
   (treesit-font-lock-rules
    :language 'macaulay2
    :feature 'assignment
    '([(assignment left: (symbol) @font-lock-variable-name-face)
       (local_assignment left: (symbol) @font-lock-variable-name-face)])

    :language 'macaulay2
    :feature 'type
    `(((symbol) @font-lock-type-face
       (:match ,(M2-ts-mode--symbol-regexp M2-symbols-type-regexp)
               @font-lock-type-face)))

    :language 'macaulay2
    :feature 'builtin
    `(((symbol) @font-lock-builtin-face
       (:match ,(M2-ts-mode--symbol-regexp M2-symbols-function-regexp)
               @font-lock-builtin-face)))

    :language 'macaulay2
    :feature 'constant
    `(((symbol) @font-lock-constant-face
       (:match ,(M2-ts-mode--symbol-regexp M2-symbols-constant-regexp)
               @font-lock-constant-face)))))
  "Tree-sitter font-lock settings for `M2-ts-mode'.")

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;; indentation
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

;; Port of the grammar's queries/indents.scm.  As there, a line is
;; indented one step past the line where the innermost @indent.begin
;; node around it starts, if that is an earlier line, and a closing
;; bracket (@indent.branch) takes that step back.  Nodes that start on
;; the same line therefore add one step between them, not one each.

(defun M2-ts-mode--indent-begin (parent bol)
  "Return the innermost indenting node at or above PARENT before BOL.
This is the innermost node matching `M2-ts-mode--indent-begin-regexp'
that starts on a line before the one containing BOL, or nil."
  (let ((line-start (save-excursion (goto-char bol) (line-beginning-position))))
    (treesit-parent-until
     parent
     (lambda (node)
       (and (string-match-p M2-ts-mode--indent-begin-regexp
                            (treesit-node-type node))
            (< (treesit-node-start node) line-start)))
     t)))

(defun M2-ts-mode--indent-begin-p (_node parent bol)
  "Return non-nil if an indenting node at or above PARENT precedes BOL."
  (M2-ts-mode--indent-begin parent bol))

(defun M2-ts-mode--indent-begin-anchor (_node parent bol)
  "Return the indentation of the first line of an indenting node.
The node is the one `M2-ts-mode--indent-begin' finds from PARENT
and BOL."
  (save-excursion
    (goto-char (treesit-node-start (M2-ts-mode--indent-begin parent bol)))
    (back-to-indentation)
    (point)))

(defvar M2-ts-mode--indent-rules
  `((macaulay2
     ;; Not from indents.scm, which doesn't mark comments or strings
     ;; with @indent.ignore.  We leave them alone: reindenting a string
     ;; changes its value, and the layout of a documentation string or
     ;; a commented-out block is the author's.
     ((parent-is ,(M2-ts-mode--types-regexp "block_comment" "string_literal"
                                            "raw_string_literal"))
      no-indent 0)
     ((node-is ,(M2-ts-mode--types-regexp "block_comment" "string_content"
                                          "raw_string_content"))
      no-indent 0)

     ;; From indents.scm.
     ((not M2-ts-mode--indent-begin-p) column-0 0)
     ((node-is ,(M2-ts-mode--types-regexp ")" "]" "}" "|>"))
      M2-ts-mode--indent-begin-anchor 0)
     (catch-all M2-ts-mode--indent-begin-anchor M2-indent-level)))
  "Tree-sitter indentation rules for `M2-ts-mode'.")

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;; definitions
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

;; Function definitions and method installations, used for Imenu and
;; defun navigation, follow the @definition.function captures of the
;; grammar's queries/tags.scm, simplified.

(defun M2-ts-mode--function-definition-p (node)
  "Return non-nil if NODE assigns a function to a symbol."
  (and (string-match-p M2-ts-mode--assignment-regexp (treesit-node-type node))
       (equal (treesit-node-type (treesit-node-child-by-field-name node "right"))
              "lambda_expression")))

(defun M2-ts-mode--method-installation-p (node)
  "Return non-nil if NODE is a method installation."
  (string-match-p M2-ts-mode--installation-regexp (treesit-node-type node)))

(defun M2-ts-mode--defun-p (node)
  "Return non-nil if NODE is a function definition or method installation."
  (or (M2-ts-mode--function-definition-p node)
      (M2-ts-mode--method-installation-p node)))

(defun M2-ts-mode--defun-name (node)
  "Return the name of the function defined or method installed by NODE.
For a method, this is its signature, such as \"f(ZZ, QQ)\"."
  (when (M2-ts-mode--defun-p node)
    (treesit-node-text (treesit-node-child-by-field-name node "left") t)))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;; M2-ts-mode
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

;;;###autoload
(define-derived-mode M2-ts-mode M2-mode "Macaulay2"
  "Major mode for editing Macaulay2 source code, using tree-sitter.

\\{M2-ts-mode-map}"
  (when (treesit-ready-p 'macaulay2)
    (treesit-parser-create 'macaulay2)
    (setq-local treesit-font-lock-settings M2-ts-mode--font-lock-settings)
    (setq-local treesit-font-lock-feature-list
                '((comment definition)
                  (keyword string type)
                  (assignment builtin constant escape-sequence number)
                  (bracket delimiter function operator)))
    (setq-local treesit-simple-indent-rules M2-ts-mode--indent-rules)
    (setq-local treesit-defun-type-regexp
                (cons (concat M2-ts-mode--assignment-regexp "\\|"
                              M2-ts-mode--installation-regexp)
                      #'M2-ts-mode--defun-p))
    (setq-local treesit-defun-name-function #'M2-ts-mode--defun-name)
    (setq-local treesit-simple-imenu-settings
                `(("Function" ,M2-ts-mode--assignment-regexp
                   M2-ts-mode--function-definition-p nil)
                  ("Method" ,M2-ts-mode--installation-regexp nil nil)))
    (treesit-major-mode-setup)))

(provide 'M2-ts-mode)

;;; M2-ts-mode.el ends here
