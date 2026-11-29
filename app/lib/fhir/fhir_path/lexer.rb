require "strscan"

module Fhir
  module FhirPath
    # Turns an expression string into tokens. Keywords (and, or, is, ...) are
    # emitted as plain :ident tokens: FHIRPath lets them be member/function
    # names after a dot (`a.contains('x')`, `x.as(uri)`), so only the parser
    # knows from position whether one is an operator.
    class Lexer
      Token = Struct.new(:type, :value, :pos)

      # Longest first so "<=" is not read as "<" then "=".
      SYMBOLS = /<=|>=|!=|!~|[.,()\[\]{}+\-*\/&|<>=~]/
      IDENTIFIER = /[A-Za-z_][A-Za-z0-9_]*/
      # The escapes FHIRPath defines for string literals (plus \uXXXX).
      ESCAPES = {
        "'" => "'", '"' => '"', "`" => "`", "r" => "\r", "n" => "\n",
        "t" => "\t", "f" => "\f", "\\" => "\\", "/" => "/"
      }.freeze

      def self.tokenize(source)
        new(source).tokenize
      end

      def initialize(source)
        @scanner = StringScanner.new(source)
      end

      def tokenize
        tokens = []
        until @scanner.eos?
          next if @scanner.skip(/\s+/) || @scanner.skip(%r{//[^\n]*}) || @scanner.skip(%r{/\*.*?\*/}m)

          tokens << next_token
        end
        tokens << Token.new(:eof, nil, @scanner.pos)
      end

      private

      def next_token
        pos = @scanner.pos
        type, value = scan_token
        Token.new(type, value, pos)
      end

      def scan_token
        s = @scanner
        if s.scan(/@T(\d{2}(?::\d{2}(?::\d{2}(?:\.\d+)?)?)?)/)
          [:time, s[1]]
        elsif s.scan(/@(\d{4}(?:-\d{2}(?:-\d{2})?)?(?:T(?:\d{2}(?::\d{2}(?::\d{2}(?:\.\d+)?)?)?)?(?:Z|[+-]\d{2}:\d{2})?)?)/)
          [:datetime, s[1]]
        elsif s.peek(1) == "'"
          [:string, quoted("'")]
        elsif s.peek(1) == "`"
          [:delimited, quoted("`")]
        elsif s.scan(/\d+(?:\.\d+)?/)
          [:number, s.matched]
        elsif s.scan(/%/)
          [:env, environment_name]
        elsif s.scan(/\$(this|index|total)\b/)
          [:special, s[1]]
        elsif s.scan(IDENTIFIER)
          [:ident, s.matched]
        elsif s.scan(SYMBOLS)
          [:symbol, s.matched]
        else
          raise ParseError, "Unexpected character #{s.peek(1).inspect} at #{s.pos}"
        end
      end

      def environment_name
        s = @scanner
        return s.matched if s.scan(IDENTIFIER)
        return quoted("'") if s.peek(1) == "'"
        return quoted("`") if s.peek(1) == "`"

        raise ParseError, "Malformed environment variable at #{s.pos}"
      end

      # Reads a '...' string or `...` delimited identifier, resolving escapes.
      # An unknown escape is rejected rather than passed through: silently
      # keeping or dropping the backslash would change what a regex means.
      def quoted(delimiter)
        s = @scanner
        start = s.pos
        s.getch
        out = +""
        loop do
          char = s.getch
          raise ParseError, "Unterminated literal starting at #{start}" if char.nil?
          return out if char == delimiter

          out << (char == "\\" ? escape(start) : char)
        end
      end

      def escape(start)
        s = @scanner
        char = s.getch
        return ESCAPES[char] if ESCAPES.key?(char)
        return [s[1].hex].pack("U") if char == "u" && s.scan(/(\h{4})/)

        raise ParseError, "Unknown escape \\#{char} in literal starting at #{start}"
      end
    end
  end
end
