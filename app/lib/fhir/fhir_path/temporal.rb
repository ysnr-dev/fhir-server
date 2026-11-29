require "date"

module Fhir
  module FhirPath
    # A date / dateTime / time value with FHIRPath's partial precision
    # ("2020", "2020-03", "2020-03-01T10:00:00+09:00", "10:30").
    #
    # Comparison follows the FHIRPath rule that values of different precision
    # are comparable only if they already differ in the shared components;
    # otherwise the answer is empty (`compare` returns nil). Where the
    # combination of precisions and timezone offsets makes even that
    # uncertain, compare raises Unsupported.
    class Temporal
      DATE_TIME = /\A(\d{4})(?:-(\d{2})(?:-(\d{2})(?:T(\d{2})(?::(\d{2})(?::(\d{2}(?:\.\d+)?))?)?(Z|[+-]\d{2}:\d{2})?)?)?)?\z/
      TIME = /\A(\d{2})(?::(\d{2})(?::(\d{2}(?:\.\d+)?))?)?\z/
      # JSON `time` values always carry at least hh:mm; requiring the colon
      # keeps two-digit strings ("12") from being read as times.
      JSON_TIME = /\A\d{2}:\d{2}/

      attr_reader :kind, :parts, :offset

      # A literal from the expression text (`@2020-01-01`, `@T10:00`).
      def self.literal(text, kind)
        source = text.delete_suffix("T")
        parse(source, kind, date_time_type: text.include?("T") ? "dateTime" : "date") ||
          raise(ParseError, "Invalid date/time literal @#{text}")
      end

      # A JSON string that has the form of a date/dateTime/instant or time;
      # nil when it does not.
      def self.from_json(text)
        return nil unless text.is_a?(String)

        parse(text, :date_time) || (text.match?(JSON_TIME) ? parse(text, :time) : nil)
      end

      def self.parse(text, kind, date_time_type: nil)
        match = (kind == :time ? TIME : DATE_TIME).match(text)
        return nil unless match

        if kind == :time
          parts = time_parts(match[1], match[2], match[3])
          parts && new(:time, parts, nil, text, "time")
        else
          parse_date_time(match, text, date_time_type)
        end
      end

      def self.parse_date_time(match, text, date_time_type)
        date = [match[1], match[2], match[3]].compact.map(&:to_i)
        return nil unless Date.valid_date?(date[0], date[1] || 1, date[2] || 1)

        time = match[4] ? time_parts(match[4], match[5], match[6]) : []
        return nil if time.nil?

        type = date_time_type || (match[4] ? "dateTime" : "date")
        new(:date_time, date + time, offset_minutes(match[7]), text, type)
      end

      def self.time_parts(hour, minute, second)
        parts = [hour.to_i]
        parts << minute.to_i if minute
        parts << Rational(second) if second
        return nil if parts[0] > 23 || (parts[1] || 0) > 59 || (parts[2] || 0) >= 60

        parts
      end

      def self.offset_minutes(text)
        return nil if text.nil?
        return 0 if text == "Z"

        sign = text.start_with?("-") ? -1 : 1
        sign * ((text[1, 2].to_i * 60) + text[4, 2].to_i)
      end

      private_class_method :new, :parse_date_time, :time_parts, :offset_minutes

      def self.now(time)
        parse(time.iso8601(3), :date_time, date_time_type: "dateTime")
      end

      def self.today(date)
        parse(date.iso8601, :date_time, date_time_type: "date")
      end

      def initialize(kind, parts, offset, source, type_name)
        @kind = kind
        @parts = parts.freeze
        @offset = offset
        @source = source.dup.freeze
        @type_name = type_name
        freeze
      end

      attr_reader :type_name

      def to_s
        @source
      end

      # -1 / 0 / 1, or nil when FHIRPath says the comparison is empty
      # (precisions differ and the shared components are equal).
      def compare(other)
        raise Unsupported, "Cannot compare a date with a time" unless kind == other.kind
        return componentwise(parts, other.parts) if kind == :time

        if timed? && other.timed?
          compare_timed(other)
        elsif !timed? && !other.timed?
          componentwise(parts, other.parts)
        elsif timed?
          other.compare_date_with_timed(self)&.-@
        else
          compare_date_with_timed(other)
        end
      end

      def timed?
        kind == :date_time && parts.size > 3
      end

      protected

      # self is date-only, `timed` has a time. A date has no timezone, so
      # which calendar day `timed` falls on is uncertain by up to a day
      # either way; answer only if the result is the same for all of them.
      def compare_date_with_timed(timed)
        return componentwise(parts, timed.parts) if timed.offset.nil?

        day = Date.new(*timed.parts.first(3))
        results = [-1, 0, 1].map do |shift|
          shifted = day + shift
          componentwise(parts, [shifted.year, shifted.month, shifted.day, 0])
        end
        return results.first if results.uniq.size == 1

        raise Unsupported, "Date vs dateTime comparison depends on the timezone"
      end

      # The components shifted to UTC, at the value's own precision.
      def utc_parts
        return parts if offset.nil? || offset.zero?
        if parts.size == 4 && (offset % 60).nonzero?
          raise Unsupported, "Cannot normalize an hour-precision time with a fractional-hour offset"
        end

        year, month, day, hour, minute, second = parts
        utc = Time.utc(year, month, day, hour, minute || 0, second || 0) - (offset * 60)
        [utc.year, utc.month, utc.day, utc.hour, utc.min, utc.sec + utc.subsec].first(parts.size)
      end

      private

      def compare_timed(other)
        if offset.nil? != other.offset.nil?
          raise Unsupported, "Cannot compare a dateTime with a timezone to one without"
        end

        componentwise(utc_parts, other.utc_parts)
      end

      def componentwise(mine, theirs)
        [mine.size, theirs.size].min.times do |i|
          order = mine[i] <=> theirs[i]
          return order unless order.zero?
        end
        mine.size == theirs.size ? 0 : nil
      end
    end
  end
end
