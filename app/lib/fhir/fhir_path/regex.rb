module Fhir
  module FhirPath
    # Translates the regular expressions used by matches()/replaceMatches()
    # into Ruby Regexps.
    #
    # Invariants are written against the reference implementation's regex
    # engine (java.util.regex). Ruby's syntax is close but not identical, and
    # a pattern that silently means something else would turn into a wrong
    # accept/reject, so this is a whitelist: only constructs known to behave
    # the same in both engines pass; anything else is Unsupported.
    module Regex
      # Guards against catastrophic backtracking on user-supplied values.
      TIMEOUT_SECONDS = 1
      CACHE_LIMIT = 1_000
      CACHE = Concurrent::Map.new
      private_constant :CACHE

      # Escapes that mean the same character class in Java and Ruby.
      # Deliberately absent: \b \B (word-boundary rules differ for non-ASCII),
      # \h \v \R \X \Q \E \G \z \Z \A, back-references and octal escapes.
      CLASS_ESCAPES = "dDsSwW".freeze
      CONTROL_ESCAPES = "nrtf".freeze
      ASCII_PUNCTUATION = /[!-\/:-@\[-`{-~]/
      UNICODE_PROPERTIES = %w[L Lu Ll N Nd].freeze
      GROUP_PREFIXES = ["(?:", "(?=", "(?!", "(?<=", "(?<!"].freeze

      module_function

      def compile(pattern)
        cached = CACHE[pattern]
        return cached if cached

        regexp = Regexp.new(translate(pattern), timeout: TIMEOUT_SECONDS)
        CACHE[pattern.dup.freeze] = regexp if CACHE.size < CACHE_LIMIT
        regexp
      rescue RegexpError => e
        raise Unsupported, "Regular expression #{pattern.inspect} cannot be used: #{e.message}"
      end

      def translate(pattern)
        out = +""
        in_class = false
        i = 0
        while i < pattern.size
          char = pattern[i]
          if char == "\\"
            i += translate_escape(pattern, i, out)
          elsif in_class
            # Nested classes / intersections exist in both engines but with
            # different rules.
            reject(pattern, "nested character class") if char == "[" || pattern[i, 2] == "&&"
            in_class = false if char == "]"
            out << char
            i += 1
          else
            i += translate_outside_class(pattern, i, out)
            in_class = true if char == "["
          end
        end
        reject(pattern, "unterminated character class") if in_class
        out
      end

      # Appends the translation of the token at `index` (outside a character
      # class) and returns how many characters it consumed.
      def translate_outside_class(pattern, index, out)
        case pattern[index]
        when "^"
          # Java's ^ / $ (no MULTILINE) anchor to the whole input; Ruby's are
          # per line.
          out << "\\A"
        when "$"
          out << "\\Z"
        when "["
          negated = pattern[index + 1] == "^"
          first = pattern[index + (negated ? 2 : 1)]
          # A leading "]" is literal in one engine and a syntax error in the other.
          reject(pattern, "character class starting with ]") if first == "]"
          out << (negated ? "[^" : "[")
          return negated ? 2 : 1
        when "("
          if pattern[index + 1] == "?" && GROUP_PREFIXES.none? { |prefix| pattern[index..].start_with?(prefix) }
            reject(pattern, "group flags / named groups")
          end
          out << "("
        when "+"
          # `{n}+` is possessive in Java but a nested repeat in Ruby.
          reject(pattern, "possessive quantifier") if pattern[index - 1] == "}" && index.positive?
          out << "+"
        else
          out << pattern[index]
        end
        1
      end

      def translate_escape(pattern, index, out)
        following = pattern[index + 1]
        reject(pattern, "trailing backslash") if following.nil?

        if CLASS_ESCAPES.include?(following) || CONTROL_ESCAPES.include?(following) ||
           following.match?(ASCII_PUNCTUATION)
          out << "\\" << following
          2
        elsif following == "u" && pattern[index + 2, 4].to_s.match?(/\A\h{4}\z/)
          out << pattern[index, 6]
          6
        elsif "pP".include?(following) && (property = pattern[index + 2..][/\A\{(\w+)\}/, 1]) &&
              UNICODE_PROPERTIES.include?(property)
          out << pattern[index, property.size + 4]
          property.size + 4
        else
          reject(pattern, "escape \\#{following}")
        end
      end

      def reject(pattern, reason)
        raise Unsupported, "Regular expression #{pattern.inspect} uses an unsupported construct (#{reason})"
      end
    end
  end
end
