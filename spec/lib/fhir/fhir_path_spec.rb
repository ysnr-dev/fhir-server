require "rails_helper"

RSpec.describe Fhir::FhirPath do
  def evaluate(expression, node = {}, **options)
    described_class.evaluate(expression, node, **options)
  end

  def check(expression, node = {}, **options)
    described_class.check(expression, node, **options)
  end

  let(:patient) do
    {
      "resourceType" => "Patient",
      "id" => "p1",
      "active" => true,
      "name" => [
        { "use" => "official", "family" => "Yamada", "given" => %w[Taro Jiro] },
        { "use" => "nickname", "given" => ["Tac"] }
      ],
      "birthDate" => "1970-03-01",
      "_birthDate" => { "extension" => [{ "url" => "http://example.org/birthTime", "valueDateTime" => "1970-03-01T10:00:00+09:00" }] },
      "multipleBirthInteger" => 2
    }
  end

  let(:observation) do
    {
      "resourceType" => "Observation",
      "status" => "final",
      "code" => { "coding" => [{ "system" => "http://loinc.org", "code" => "8480-6" }] },
      "valueQuantity" => { "value" => 120.5, "unit" => "mmHg", "system" => "http://unitsofmeasure.org", "code" => "mm[Hg]" }
    }
  end

  describe ".evaluate" do
    describe "literals" do
      it "evaluates strings with escapes" do
        expect(evaluate("'it\\'s \\\\ \\u0041\\n'")).to eq(["it's \\ A\n"])
      end

      it "evaluates numbers, booleans and the empty collection" do
        expect(evaluate("42")).to eq([42])
        expect(evaluate("1.50")).to eq([BigDecimal("1.5")])
        expect(evaluate("true")).to eq([true])
        expect(evaluate("false")).to eq([false])
        expect(evaluate("{}")).to eq([])
      end

      it "evaluates date/time literals" do
        expect(evaluate("@2020-01-01")).to eq(["2020-01-01"])
        expect(evaluate("@2020-01-01T10:00:00Z")).to eq(["2020-01-01T10:00:00Z"])
        expect(evaluate("@T10:30")).to eq(["10:30"])
      end

      it "rejects quantity literals" do
        expect { evaluate("1 'cm'") }.to raise_error(described_class::Unsupported)
        expect { evaluate("4 days") }.to raise_error(described_class::Unsupported)
      end

      it "skips comments" do
        expect(evaluate("1 /* one */ + 2 // three")).to eq([3])
      end
    end

    describe "path navigation" do
      it "expands arrays into a collection" do
        expect(evaluate("name.given", patient)).to eq(%w[Taro Jiro Tac])
        expect(evaluate("name.family", patient)).to eq(["Yamada"])
      end

      it "returns empty for missing elements" do
        expect(evaluate("telecom.value", patient)).to eq([])
      end

      it "treats a leading resource type name as a filter on the context" do
        expect(evaluate("Patient.name.family", patient)).to eq(["Yamada"])
        expect(evaluate("Observation.name.family", patient)).to eq([])
        expect(evaluate("Resource.id", patient)).to eq(["p1"])
        expect(evaluate("DomainResource.id", patient)).to eq(["p1"])
        expect(evaluate("DomainResource.id", { "resourceType" => "Bundle", "id" => "b" })).to eq([])
      end

      it "does not guess when a type name is applied to a non-resource context" do
        expect { evaluate("Quantity.value", { "value" => 1 }) }.to raise_error(described_class::Unsupported)
      end

      it "supports indexers" do
        expect(evaluate("name[1].given", patient)).to eq(["Tac"])
        expect(evaluate("name[5]", patient)).to eq([])
        expect(evaluate("name.given[0]", patient)).to eq(["Taro"])
      end

      it "supports delimited identifiers" do
        expect(evaluate("text.`div`", { "text" => { "div" => "<div/>" } })).to eq(["<div/>"])
      end

      it "supports $this and $index" do
        expect(evaluate("name.given.where($this = 'Jiro')", patient)).to eq(["Jiro"])
        expect(evaluate("name.given.where($index > 0)", patient)).to eq(%w[Jiro Tac])
        expect(evaluate("$this.id", patient)).to eq(["p1"])
        expect { evaluate("$index", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("$total", patient) }.to raise_error(described_class::Unsupported)
      end
    end

    describe "environment variables" do
      let(:contained) { { "resourceType" => "Organization", "id" => "o1" } }
      let(:container) { { "resourceType" => "Patient", "id" => "p1", "contained" => [contained] } }

      it "resolves %resource, %rootResource and %context" do
        element = { "reference" => "#o1" }
        expect(evaluate("%resource.id", element, resource: contained, root_resource: container)).to eq(["o1"])
        expect(evaluate("%rootResource.id", element, resource: contained, root_resource: container)).to eq(["p1"])
        expect(evaluate("%context.reference", element, resource: contained)).to eq(["#o1"])
      end

      it "defaults %resource to the node and %rootResource to %resource" do
        expect(evaluate("%resource.id", patient)).to eq(["p1"])
        expect(evaluate("%rootResource.id", patient)).to eq(["p1"])
        expect(evaluate("%rootResource.id", { "a" => 1 }, resource: contained)).to eq(["o1"])
      end

      it "resolves terminology constants" do
        expect(evaluate("%ucum")).to eq(["http://unitsofmeasure.org"])
        expect(evaluate("%sct")).to eq(["http://snomed.info/sct"])
        expect(evaluate("%loinc")).to eq(["http://loinc.org"])
        expect(evaluate("%`vs-administrative-gender`")).to eq(["http://hl7.org/fhir/ValueSet/administrative-gender"])
        expect(evaluate("%`ext-patient-birthTime`")).to eq(["http://hl7.org/fhir/StructureDefinition/patient-birthTime"])
      end

      it "rejects unknown variables" do
        expect { evaluate("%unknown") }.to raise_error(described_class::Unsupported)
      end
    end

    describe "choice types" do
      it "resolves value to value[x]" do
        expect(evaluate("value.unit", observation)).to eq(["mmHg"])
        expect(evaluate("value.exists()", observation)).to eq([true])
        expect(evaluate("multipleBirth", patient)).to eq([2])
        expect(evaluate("value", { "valueBoolean" => false })).to eq([false])
        expect(evaluate("value", { "valueCodeableConcept" => { "text" => "x" } })).to eq([{ "text" => "x" }])
      end

      it "prefers the plain key when it exists" do
        expect(evaluate("value", { "value" => 1, "valueString" => "x" })).to eq([1])
      end

      it "does not match arbitrary capitalized suffixes" do
        expect(evaluate("value", { "valueSet" => "http://example.org/vs" })).to eq([])
        expect(evaluate("answer", { "answerOption" => [{ "valueString" => "a" }] })).to eq([])
      end

      it "does not treat R4 siblings that merely look like a choice as one" do
        report = { "resourceType" => "DiagnosticReport", "conclusionCode" => [{ "text" => "x" }] }
        expect(evaluate("conclusion.exists()", report)).to eq([false])
        expect(evaluate("subscriber.exists()", { "subscriberId" => "1" })).to eq([false])
      end

      it "sees a choice element that only has a primitive extension" do
        extension = { "url" => "http://example.org", "_valueString" => { "extension" => [{ "url" => "http://x", "valueCode" => "y" }] } }
        expect(evaluate("value.exists()", extension)).to eq([true])
        expect(evaluate("value.hasValue()", extension)).to eq([false])
      end

      it "answers ofType / is / as from the choice suffix" do
        expect(evaluate("value.ofType(Quantity).unit", observation)).to eq(["mmHg"])
        expect(evaluate("value.ofType(FHIR.Quantity).unit", observation)).to eq(["mmHg"])
        expect(evaluate("value.ofType(string)", observation)).to eq([])
        expect(evaluate("value is Quantity", observation)).to eq([true])
        expect(evaluate("value is string", observation)).to eq([false])
        expect(evaluate("value.is(Quantity)", observation)).to eq([true])
        expect(evaluate("(value as Quantity).unit", observation)).to eq(["mmHg"])
        expect(evaluate("(value as string).exists()", observation)).to eq([false])
        expect(evaluate("value.as(CodeableConcept)", observation)).to eq([])
      end

      it "treats System type names as their FHIR primitive counterparts" do
        expect(evaluate("answer is Boolean", { "answerBoolean" => true })).to eq([true])
        expect(evaluate("answer is System.Boolean", { "answerBoolean" => true })).to eq([true])
        expect(evaluate("answer is Boolean", { "answerString" => "x" })).to eq([false])
      end
    end

    describe "type tests without type information" do
      it "answers what the JSON shape decides" do
        expect(evaluate("active is boolean", patient)).to eq([true])
        expect(evaluate("active is string", patient)).to eq([false])
        expect(evaluate("id is Quantity", patient)).to eq([false])
        expect(evaluate("name.first() is string", patient)).to eq([false])
        expect(evaluate("id is boolean", patient)).to eq([false])
        expect(evaluate("'abc' is String", patient)).to eq([true])
        expect(evaluate("1 is Integer", patient)).to eq([true])
        expect(evaluate("1.5 is Integer", patient)).to eq([false])
      end

      it "recognizes resources by resourceType" do
        bundle = { "resourceType" => "Bundle", "entry" => [{ "resource" => { "resourceType" => "Composition" } }] }
        expect(evaluate("entry.first().resource.is(Composition)", bundle)).to eq([true])
        expect(evaluate("entry.first().resource.is(MessageHeader)", bundle)).to eq([false])
        expect(evaluate("entry.resource.ofType(Composition).count()", bundle)).to eq([1])
        expect(evaluate("entry.first().resource is Resource", bundle)).to eq([true])
        expect(evaluate("entry.first() is Composition", bundle)).to eq([false])
      end

      it "raises Unsupported when JSON cannot decide" do
        expect { evaluate("id is string", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("id.as(uri)", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("name.first() is HumanName", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("multipleBirthInteger is integer", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("value is string", { "valueCode" => "x" }) }.to raise_error(described_class::Unsupported)
        expect { evaluate("id is UnknownType", patient) }.to raise_error(described_class::Unsupported)
      end
    end

    describe "primitive extensions (_name)" do
      it "navigates extension and id of a primitive" do
        expect(evaluate("birthDate.extension.url", patient)).to eq(["http://example.org/birthTime"])
        expect(evaluate("birthDate.extension.value", patient)).to eq(["1970-03-01T10:00:00+09:00"])
        expect(evaluate("birthDate.extension('http://example.org/birthTime').exists()", patient)).to eq([true])
        expect(evaluate("birthDate.extension('http://example.org/other').exists()", patient)).to eq([false])
        expect(evaluate("status.id", { "status" => "final", "_status" => { "id" => "s1" } })).to eq(["s1"])
        expect(evaluate("id.extension", patient)).to eq([])
      end

      it "sees a primitive that only has an extension" do
        node = { "_birthDate" => { "extension" => [{ "url" => "http://x", "valueCode" => "unknown" }] } }
        expect(evaluate("birthDate.exists()", node)).to eq([true])
        expect(evaluate("birthDate.hasValue()", node)).to eq([false])
        expect(evaluate("birthDate.extension.value", node)).to eq(["unknown"])
        expect(evaluate("birthDate", node)).to eq([nil])
      end

      it "aligns primitive arrays with their _name array by index" do
        name = { "given" => ["Taro", nil], "_given" => [nil, { "extension" => [{ "url" => "http://x", "valueCode" => "masked" }] }] }
        expect(evaluate("given.count()", name)).to eq([2])
        expect(evaluate("given.where(hasValue())", name)).to eq(["Taro"])
        expect(evaluate("given[1].extension.value", name)).to eq(["masked"])
        expect(evaluate("given[0].extension", name)).to eq([])
      end

      it "counts a primitive and its _name sibling as one child" do
        node = { "status" => "final", "_status" => { "id" => "s1" }, "_issued" => { "extension" => [{ "url" => "http://x" }] } }
        expect(evaluate("children().count()", node)).to eq([2])
      end

      it "does not navigate to the value of a primitive" do
        expect { evaluate("id.value", patient) }.to raise_error(described_class::Unsupported)
      end
    end

    describe "children() and descendants()" do
      it "returns child elements with arrays expanded, excluding resourceType" do
        expect(evaluate("children().count()", { "resourceType" => "Basic", "id" => "x", "identifier" => [{}, {}] })).to eq([3])
      end

      it "walks the tree recursively" do
        node = { "item" => [{ "linkId" => "1", "item" => [{ "linkId" => "1.1" }] }, { "linkId" => "2" }] }
        expect(evaluate("descendants().linkId", node)).to eq(%w[1 1.1 2])
        expect(evaluate("descendants().count()", node)).to eq([6])
        expect(evaluate("repeat(item).linkId", node)).to eq(%w[1 2 1.1])
      end
    end

    describe "hasValue()" do
      it "is true only for a single primitive with a value" do
        expect(evaluate("id.hasValue()", patient)).to eq([true])
        expect(evaluate("name.first().hasValue()", patient)).to eq([false])
        expect(evaluate("telecom.hasValue()", patient)).to eq([false])
        expect(evaluate("name.given.hasValue()", patient)).to eq([false])
      end
    end

    describe "arithmetic and string operators" do
      it "honours precedence" do
        expect(evaluate("1 + 2 * 3")).to eq([7])
        expect(evaluate("(1 + 2) * 3")).to eq([9])
        expect(evaluate("-1 + 2")).to eq([1])
        expect(evaluate("-(1 + 2)")).to eq([-3])
        expect(evaluate("10 - 2 - 3")).to eq([5])
        expect(evaluate("1 + 1 = 2")).to eq([true])
        expect(evaluate("1 | 2 | 1")).to eq([1, 2])
        expect(evaluate("2 > 1 = true")).to eq([true])
      end

      it "computes / div mod" do
        expect(evaluate("7 / 2")).to eq([BigDecimal("3.5")])
        expect(evaluate("7 div 2")).to eq([3])
        expect(evaluate("7 mod 2")).to eq([1])
        expect(evaluate("1 / 0")).to eq([])
        expect(evaluate("1 div 0")).to eq([])
        expect(evaluate("1.5 + 1")).to eq([BigDecimal("2.5")])
      end

      it "concatenates strings with + and &" do
        expect(evaluate("'a' + 'b'")).to eq(["ab"])
        expect(evaluate("'a' + {}")).to eq([])
        expect(evaluate("'a' & {}")).to eq(["a"])
        expect(evaluate("{} & 'b' & 'c'")).to eq(["bc"])
        expect(evaluate("'#' + id", patient)).to eq(["#p1"])
      end

      it "propagates empty and rejects type mismatches" do
        expect(evaluate("1 + {}")).to eq([])
        expect { evaluate("1 + 'a'") }.to raise_error(described_class::Unsupported)
        expect { evaluate("-'a'") }.to raise_error(described_class::Unsupported)
        expect { evaluate("name.given + 'x'", patient) }.to raise_error(described_class::Unsupported)
      end
    end

    describe "equality" do
      it "compares primitives" do
        expect(evaluate("'a' = 'a'")).to eq([true])
        expect(evaluate("'a' != 'b'")).to eq([true])
        expect(evaluate("1 = 1.0")).to eq([true])
        expect(evaluate("'1' = 1")).to eq([false])
        expect(evaluate("true = 'true'")).to eq([false])
        expect(evaluate("active = true", patient)).to eq([true])
        expect(evaluate("value.value = 120.5", observation)).to eq([true])
      end

      it "propagates empty" do
        expect(evaluate("{} = 1")).to eq([])
        expect(evaluate("1 != {}")).to eq([])
        expect(evaluate("telecom.value = 'x'", patient)).to eq([])
      end

      it "compares collections pairwise in order" do
        expect(evaluate("name.given = ('Taro' | 'Jiro' | 'Tac')", patient)).to eq([true])
        expect(evaluate("name.given = ('Jiro' | 'Taro' | 'Tac')", patient)).to eq([false])
        expect(evaluate("name.given = 'Taro'", patient)).to eq([false])
      end

      it "compares complex elements deeply" do
        node = { "a" => { "system" => "s", "code" => "c" }, "b" => { "code" => "c", "system" => "s" }, "c" => { "system" => "s" } }
        expect(evaluate("a = b", node)).to eq([true])
        expect(evaluate("a = c", node)).to eq([false])
        expect(evaluate("a = 'x'", node)).to eq([false])
      end

      it "compares date literals with JSON dates" do
        expect(evaluate("birthDate = @1970-03-01", patient)).to eq([true])
        expect(evaluate("birthDate != @1970-03-02", patient)).to eq([true])
        expect(evaluate("birthDate = @1970", patient)).to eq([])
        expect(evaluate("id = @1970-03-01", patient)).to eq([false])
        expect(evaluate("@2020-01-01T10:00:00+09:00 = @2020-01-01T01:00:00Z")).to eq([true])
      end

      it "does not guess when different date-shaped JSON strings may be the same instant" do
        node = { "a" => "2020-01-01T10:00:00+09:00", "b" => "2020-01-01T01:00:00Z", "c" => "2020-01-02T01:00:00Z" }
        expect { evaluate("a = b", node) }.to raise_error(described_class::Unsupported)
        expect(evaluate("a = c", node)).to eq([false])
        expect(evaluate("a = a", node)).to eq([true])
      end

      it "uses the choice type to compare dateTimes" do
        node = { "x" => { "valueDateTime" => "2020-01-01T10:00:00+09:00" }, "y" => { "valueDateTime" => "2020-01-01T01:00:00Z" } }
        expect(evaluate("x.value = y.value", node)).to eq([true])
      end

      it "supports equivalence" do
        expect(evaluate("'Abc  def' ~ 'abc DEF'")).to eq([true])
        expect(evaluate("'a' !~ 'b'")).to eq([true])
        expect(evaluate("{} ~ {}")).to eq([true])
        expect(evaluate("1 ~ {}")).to eq([false])
        expect(evaluate("(1 | 2) ~ (2 | 1)")).to eq([true])
        expect(evaluate("1.0 ~ 1")).to eq([true])
        expect(evaluate("1 ~ 2")).to eq([false])
        expect { evaluate("1.01 ~ 1.0") }.to raise_error(described_class::Unsupported)
      end
    end

    describe "ordering" do
      it "compares numbers and strings" do
        expect(evaluate("1 < 2")).to eq([true])
        expect(evaluate("2 <= 2.0")).to eq([true])
        expect(evaluate("'a' > 'b'")).to eq([false])
        expect(evaluate("value.value >= 100", observation)).to eq([true])
        expect(evaluate("1 < {}")).to eq([])
      end

      it "compares dates with FHIRPath precision rules" do
        expect(evaluate("@2020-01-01 < @2020-02-01")).to eq([true])
        expect(evaluate("@2020 < @2021-05")).to eq([true])
        expect(evaluate("@2020 < @2020-05")).to eq([])
        expect(evaluate("@2020-01-01T10:00:00+09:00 < @2020-01-01T02:00:00Z")).to eq([true])
        expect(evaluate("@T10:00 < @T11:30")).to eq([true])
        expect(evaluate("birthDate < @2000-01-01", patient)).to eq([true])
        expect(evaluate("birthDate < today()", patient)).to eq([true])
        expect(evaluate("now() > @2020-01-01T00:00:00Z", patient)).to eq([true])
      end

      it "orders date-shaped JSON strings as dates" do
        node = { "start" => "2020-01-01T10:00:00+09:00", "end" => "2020-01-01T02:00:00Z" }
        expect(evaluate("start <= end", node)).to eq([true])
        expect(evaluate("start > end", node)).to eq([false])
      end

      it "raises Unsupported when the answer depends on an unknown timezone" do
        node = { "start" => "2020-01-02", "end" => "2020-01-01T23:00:00-05:00" }
        expect { evaluate("start <= end", node) }.to raise_error(described_class::Unsupported)
        expect(evaluate("start <= end", node.merge("end" => "2020-01-05T23:00:00-05:00"))).to eq([true])
      end

      it "orders quantities only when they share a coded unit" do
        range = {
          "low" => { "value" => 1, "system" => "http://unitsofmeasure.org", "code" => "mg" },
          "high" => { "value" => 2.5, "system" => "http://unitsofmeasure.org", "code" => "mg" }
        }
        expect(evaluate("low <= high", range)).to eq([true])
        range["high"]["code"] = "g"
        expect { evaluate("low <= high", range) }.to raise_error(described_class::Unsupported)
      end

      it "rejects comparisons FHIRPath defines as errors" do
        expect { evaluate("1 < 'a'") }.to raise_error(described_class::Unsupported)
        expect { evaluate("name.given < 'a'", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("id < birthDate", patient) }.to raise_error(described_class::Unsupported)
      end
    end

    describe "three-valued logic" do
      {
        "true and true" => [true], "true and false" => [false], "true and {}" => [],
        "false and {}" => [false], "{} and false" => [false], "{} and true" => [], "{} and {}" => [],
        "true or {}" => [true], "{} or true" => [true], "false or {}" => [], "{} or false" => [],
        "false or false" => [false], "{} or {}" => [],
        "true xor false" => [true], "true xor true" => [false], "true xor {}" => [], "{} xor {}" => [],
        "true implies true" => [true], "true implies false" => [false], "true implies {}" => [],
        "false implies true" => [true], "false implies false" => [true], "false implies {}" => [true],
        "{} implies true" => [true], "{} implies false" => [], "{} implies {}" => [],
        "true or false and false" => [true],
        "false implies false or false" => [true],
        "{}.not()" => [], "true.not()" => [false], "false.not()" => [true]
      }.each do |expression, expected|
        it "#{expression} => #{expected.inspect}" do
          expect(evaluate(expression)).to eq(expected)
        end
      end

      it "treats a single non-boolean as true (singleton evaluation)" do
        expect(evaluate("id and true", patient)).to eq([true])
        expect(evaluate("id.not()", patient)).to eq([false])
      end

      it "rejects multi-item operands" do
        expect { evaluate("name.given and true", patient) }.to raise_error(described_class::Unsupported)
      end

      it "skips an undecidable right side when the left side decides" do
        expect(evaluate("true or id.as(uri).exists()", patient)).to eq([true])
        expect(evaluate("false and id.as(uri).exists()", patient)).to eq([false])
        expect(evaluate("false implies id.as(uri).exists()", patient)).to eq([true])
      end
    end

    describe "membership and set operators" do
      it "supports in / contains" do
        expect(evaluate("'b' in ('a' | 'b')")).to eq([true])
        expect(evaluate("'c' in ('a' | 'b')")).to eq([false])
        expect(evaluate("{} in ('a' | 'b')")).to eq([])
        expect(evaluate("'a' in {}")).to eq([false])
        expect(evaluate("name.given contains 'Jiro'", patient)).to eq([true])
        expect(evaluate("name.given contains 'x'", patient)).to eq([false])
      end

      it "supports union, combine, intersect, exclude, distinct" do
        expect(evaluate("(1 | 2).union(2 | 3)")).to eq([1, 2, 3])
        expect(evaluate("(1 | 2).combine(2 | 3)")).to eq([1, 2, 2, 3])
        expect(evaluate("(1 | 2 | 3).intersect(2 | 3 | 4)")).to eq([2, 3])
        expect(evaluate("(1 | 2 | 3).exclude(2)")).to eq([1, 3])
        expect(evaluate("(1).combine(1).distinct()")).to eq([1])
        expect(evaluate("(1).combine(1).isDistinct()")).to eq([false])
        expect(evaluate("name.given.isDistinct()", patient)).to eq([true])
      end

      it "supports subsetOf / supersetOf" do
        expect(evaluate("(1 | 2).subsetOf(1 | 2 | 3)")).to eq([true])
        expect(evaluate("(1 | 4).subsetOf(1 | 2 | 3)")).to eq([false])
        expect(evaluate("(1 | 2 | 3).supersetOf(1 | 2)")).to eq([true])
      end
    end

    describe "existence and filtering functions" do
      it "supports exists, empty, count" do
        expect(evaluate("name.exists()", patient)).to eq([true])
        expect(evaluate("name.exists(use = 'official')", patient)).to eq([true])
        expect(evaluate("name.exists(use = 'old')", patient)).to eq([false])
        expect(evaluate("telecom.empty()", patient)).to eq([true])
        expect(evaluate("name.count()", patient)).to eq([2])
      end

      it "supports all and the boolean aggregates" do
        expect(evaluate("name.all(given.exists())", patient)).to eq([true])
        expect(evaluate("name.all(family.exists())", patient)).to eq([false])
        expect(evaluate("telecom.all(value.exists())", patient)).to eq([true])
        expect(evaluate("(true | false).allTrue()")).to eq([false])
        expect(evaluate("(true | false).anyTrue()")).to eq([true])
        expect(evaluate("(true | false).allFalse()")).to eq([false])
        expect(evaluate("(true | false).anyFalse()")).to eq([true])
        expect(evaluate("{}.allTrue()")).to eq([true])
        expect { evaluate("(1 | 2).allTrue()") }.to raise_error(described_class::Unsupported)
      end

      it "supports where, select, repeat" do
        expect(evaluate("name.where(use = 'nickname').given", patient)).to eq(["Tac"])
        expect(evaluate("name.select(given.first())", patient)).to eq(%w[Taro Tac])
        expect(evaluate("name.select(given.count())", patient)).to eq([2, 1])
      end

      it "supports subsetting" do
        expect(evaluate("name.given.first()", patient)).to eq(["Taro"])
        expect(evaluate("name.given.last()", patient)).to eq(["Tac"])
        expect(evaluate("name.given.tail()", patient)).to eq(%w[Jiro Tac])
        expect(evaluate("name.given.skip(1)", patient)).to eq(%w[Jiro Tac])
        expect(evaluate("name.given.take(2)", patient)).to eq(%w[Taro Jiro])
        expect(evaluate("name.family.single()", patient)).to eq(["Yamada"])
        expect { evaluate("name.given.single()", patient) }.to raise_error(described_class::Unsupported)
      end

      it "supports iif, evaluating only the chosen branch" do
        expect(evaluate("iif(active, 'yes', 'no')", patient)).to eq(["yes"])
        expect(evaluate("iif(telecom.exists(), 'yes', 'no')", patient)).to eq(["no"])
        expect(evaluate("iif(telecom.exists(), 'yes')", patient)).to eq([])
        expect(evaluate("iif(true, 1, id.as(uri))", patient)).to eq([1])
      end

      it "returns the input from trace()" do
        expect(evaluate("name.given.trace('given').count()", patient)).to eq([3])
        expect(evaluate("name.trace('unmatched', given).count()", patient)).to eq([2])
      end
    end

    describe "string and conversion functions" do
      it "supports the string functions" do
        expect(evaluate("'abcdef'.length()")).to eq([6])
        expect(evaluate("'abcdef'.startsWith('abc')")).to eq([true])
        expect(evaluate("'abcdef'.endsWith('abc')")).to eq([false])
        expect(evaluate("'abcdef'.contains('cd')")).to eq([true])
        expect(evaluate("'abcdef'.substring(1)")).to eq(["bcdef"])
        expect(evaluate("'abcdef'.substring(1, 2)")).to eq(["bc"])
        expect(evaluate("'abcdef'.substring(9)")).to eq([])
        expect(evaluate("'abcdef'.indexOf('cd')")).to eq([2])
        expect(evaluate("'abcdef'.indexOf('x')")).to eq([-1])
        expect(evaluate("'aBc'.upper()")).to eq(["ABC"])
        expect(evaluate("'aBc'.lower()")).to eq(["abc"])
        expect(evaluate("' a '.trim()")).to eq(["a"])
        expect(evaluate("'a.b.c'.replace('.', '/')")).to eq(["a/b/c"])
        expect(evaluate("'Patient.name.given'.replaceMatches('\\\\..*', '')")).to eq(["Patient"])
      end

      it "returns empty for empty input or argument and rejects non-strings" do
        expect(evaluate("telecom.value.startsWith('a')", patient)).to eq([])
        expect(evaluate("id.startsWith(telecom.value)", patient)).to eq([])
        expect { evaluate("name.given.length()", patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("multipleBirth.length()", patient) }.to raise_error(described_class::Unsupported)
      end

      it "matches regular expressions anywhere in the string" do
        expect(evaluate("'abc123'.matches('[0-9]+')")).to eq([true])
        expect(evaluate("'abc123'.matches('^[0-9]+$')")).to eq([false])
        expect(evaluate("'123'.matches('^[0-9]+$')")).to eq([true])
        expect(evaluate("'a\nb'.matches('^b')")).to eq([false])
        expect(evaluate("'Abc_1'.matches('[A-Z]([A-Za-z0-9_]){0,254}')")).to eq([true])
        expect(evaluate("'http://hl7.org/fhirpath/System.String'.matches('^http:\\\\/\\\\/hl7\\\\.org\\\\/fhirpath\\\\/System\\\\.[A-Z][A-Za-z]+$')")).to eq([true])
      end

      it "rejects regular expressions it cannot translate faithfully" do
        ["(?i)abc", "\\\\bword", "[a-z&&[^b]]", "(?<name>a)", "\\\\1", "[[:alpha:]]", "a{2}+", "(abc"].each do |pattern|
          expect { evaluate("'abc'.matches('#{pattern}')") }.to raise_error(described_class::Unsupported), pattern
        end
      end

      it "converts values" do
        expect(evaluate("1.toString()")).to eq(["1"])
        expect(evaluate("true.toString()")).to eq(["true"])
        expect(evaluate("1.50.toString()")).to eq(["1.5"])
        expect(evaluate("value.value.toString()", observation)).to eq(["120.5"])
        expect(evaluate("'12'.toInteger()")).to eq([12])
        expect(evaluate("'1.5'.toInteger()")).to eq([])
        expect(evaluate("'x'.toInteger()")).to eq([])
        expect(evaluate("'1.5'.toDecimal()")).to eq([BigDecimal("1.5")])
        expect(evaluate("true.toInteger()")).to eq([1])
        expect(evaluate("@2020-01-01.toString().length()")).to eq([10])
      end
    end

    describe "syntax and unsupported features" do
      it "raises Unsupported (ParseError) for malformed expressions" do
        ["name.", "name..given", "(name", "name)", "name.where(", "'abc", "1 +", "a = = b", "name[0", "#", "{ 1 }", "@20"].each do |expression|
          expect { evaluate(expression, patient) }.to raise_error(described_class::ParseError), expression
        end
      end

      it "raises Unsupported for functions it does not implement, at parse time" do
        %w[reference.resolve() memberOf('http://example.org/vs') conformsTo('http://example.org/p') htmlChecks() aggregate($total+1,0)].each do |expression|
          expect { evaluate(expression, {}) }.to raise_error(described_class::Unsupported), expression
        end
      end

      it "rejects wrong argument counts" do
        expect { evaluate("name.where()", patient) }.to raise_error(described_class::ParseError)
        expect { evaluate("name.count(1)", patient) }.to raise_error(described_class::ParseError)
      end

      it "rejects contexts it cannot evaluate against" do
        expect { evaluate("id", nil) }.to raise_error(described_class::Unsupported)
        expect { evaluate(nil, patient) }.to raise_error(described_class::Unsupported)
        expect { evaluate("name.exists()", { name: [{ family: "Yamada" }] }) }.to raise_error(described_class::Unsupported)
        expect(check("name.exists()", { name: [{ family: "Yamada" }] })).to be_nil
      end
    end

    describe "memoization" do
      it "parses an expression once" do
        expression = "name.where(use = 'memoized-once').exists()"
        allow(Fhir::FhirPath::Parser).to receive(:parse).and_call_original
        3.times { evaluate(expression, patient) }
        expect(Fhir::FhirPath::Parser).to have_received(:parse).with(expression).once
      end

      it "memoizes parse failures and still raises each time" do
        expression = "memoized.failure("
        allow(Fhir::FhirPath::Parser).to receive(:parse).and_call_original
        2.times { expect { evaluate(expression, patient) }.to raise_error(described_class::ParseError) }
        expect(Fhir::FhirPath::Parser).to have_received(:parse).with(expression).once
      end

      it "is safe to use from several threads" do
        results = Array.new(8) { |i| Thread.new { check("name.count() = 2 and #{i} = #{i}", patient) } }.map(&:value)
        expect(results).to all(be(true))
      end
    end
  end

  describe ".check" do
    it "returns the boolean result" do
      expect(check("name.exists()", patient)).to be(true)
      expect(check("telecom.exists()", patient)).to be(false)
      expect(check("active", patient)).to be(true)
    end

    it "treats an empty result as satisfied" do
      expect(check("telecom.value = 'x'", patient)).to be(true)
      expect(check("{}", patient)).to be(true)
    end

    it "returns nil for non-boolean or multi-valued results" do
      expect(check("id", patient)).to be_nil
      expect(check("name.given", patient)).to be_nil
      expect(check("name.select(given.exists())", patient)).to be_nil
    end

    it "returns nil for unsupported expressions" do
      expect(check("reference.resolve().exists()", { "reference" => "Patient/1" })).to be_nil
      expect(check("code.memberOf('http://hl7.org/fhir/ValueSet/observation-codes')", observation)).to be_nil
      expect(check("conformsTo('http://hl7.org/fhir/StructureDefinition/Patient')", patient)).to be_nil
      expect(check("htmlChecks()", { "div" => "<div/>" })).to be_nil
      expect(check("id.as(uri).exists()", patient)).to be_nil
      expect(check("1 'cm' > 0", patient)).to be_nil
    end

    it "returns nil for syntax errors without raising" do
      ["name.", "((", "name.where(use = )", "", "   ", "'unterminated", "a ? b"].each do |expression|
        expect(check(expression, patient)).to be_nil, expression.inspect
      end
    end

    it "never lets an exception escape" do
      allow(Fhir::FhirPath::Evaluator).to receive(:new).and_raise(NoMethodError, "boom")
      expect(check("name.exists()", patient)).to be_nil
      expect(check(nil, patient)).to be_nil
      expect(check("name.exists()", nil)).to be_nil
      expect(check("name.exists()", Object.new)).to be_nil
    end
  end

  describe "R4 invariants" do
    describe "ele-1: hasValue() or (children().count() > id.count())" do
      let(:expression) { "hasValue() or (children().count() > id.count())" }

      it "is satisfied by an element with content" do
        expect(check(expression, { "system" => "http://loinc.org" })).to be(true)
        expect(check(expression, { "id" => "a", "code" => "x" })).to be(true)
        expect(check(expression, "final")).to be(true)
      end

      it "is violated by an empty element or one with only an id" do
        expect(check(expression, {})).to be(false)
        expect(check(expression, { "id" => "a" })).to be(false)
      end

      it "handles primitives through their _name sibling" do
        extension = { "extension" => [{ "url" => "http://x", "valueCode" => "unknown" }] }
        expect(check(expression, described_class.primitive(nil, extension))).to be(true)
        expect(check(expression, described_class.primitive("final", { "id" => "a" }))).to be(true)
        expect(check(expression, described_class.primitive(nil, { "id" => "a" }))).to be(false)
      end
    end

    describe "ext-1: extension.exists() != value.exists()" do
      let(:expression) { "extension.exists() != value.exists()" }

      it "is satisfied by exactly one of value / nested extensions" do
        expect(check(expression, { "url" => "http://x", "valueString" => "a" })).to be(true)
        expect(check(expression, { "url" => "http://x", "valueBoolean" => false })).to be(true)
        expect(check(expression, { "url" => "http://x", "extension" => [{ "url" => "y", "valueCode" => "z" }] })).to be(true)
        expect(check(expression, { "url" => "http://x", "_valueCode" => { "extension" => [{ "url" => "y", "valueCode" => "z" }] } })).to be(true)
      end

      it "is violated by both or neither" do
        expect(check(expression, { "url" => "http://x" })).to be(false)
        expect(check(expression, { "url" => "http://x", "valueString" => "a", "extension" => [{ "url" => "y", "valueCode" => "z" }] })).to be(false)
      end
    end

    describe "dom-2 / dom-4 / dom-5 / dom-6" do
      it "dom-2: contained.contained.empty()" do
        expression = "contained.contained.empty()"
        expect(check(expression, { "resourceType" => "Patient", "contained" => [{ "resourceType" => "Organization", "id" => "o" }] })).to be(true)
        expect(check(expression, { "resourceType" => "Patient" })).to be(true)
        nested = { "resourceType" => "Organization", "id" => "o", "contained" => [{ "resourceType" => "Location", "id" => "l" }] }
        expect(check(expression, { "resourceType" => "Patient", "contained" => [nested] })).to be(false)
      end

      it "dom-4: contained.meta.versionId.empty() and contained.meta.lastUpdated.empty()" do
        expression = "contained.meta.versionId.empty() and contained.meta.lastUpdated.empty()"
        ok = { "resourceType" => "Patient", "contained" => [{ "resourceType" => "Organization", "meta" => { "profile" => ["http://x"] } }] }
        expect(check(expression, ok)).to be(true)
        ok["contained"][0]["meta"]["versionId"] = "1"
        expect(check(expression, ok)).to be(false)
        updated = { "resourceType" => "Patient", "contained" => [{ "resourceType" => "Organization", "meta" => { "lastUpdated" => "2020-01-01T00:00:00Z" } }] }
        expect(check(expression, updated)).to be(false)
      end

      it "dom-5: contained.meta.security.empty()" do
        expression = "contained.meta.security.empty()"
        expect(check(expression, { "contained" => [{ "resourceType" => "Organization" }] })).to be(true)
        expect(check(expression, { "contained" => [{ "resourceType" => "Organization", "meta" => { "security" => [{ "code" => "R" }] } }] })).to be(false)
      end

      it "dom-6: text.`div`.exists()" do
        expect(check("text.`div`.exists()", { "text" => { "status" => "generated", "div" => "<div/>" } })).to be(true)
        expect(check("text.`div`.exists()", { "resourceType" => "Patient" })).to be(false)
      end

      it "dom-3 cannot be decided without type information" do
        expression = "contained.where((('#'+id in (%resource.descendants().reference | %resource.descendants().as(canonical) | " \
                     "%resource.descendants().as(uri) | %resource.descendants().as(url))) or descendants().where(reference = '#').exists() or " \
                     "descendants().where(as(canonical) = '#').exists() or descendants().where(as(canonical) = '#').exists()).not())" \
                     ".trace('unmatched', id).empty()"
        resource = {
          "resourceType" => "Observation", "subject" => { "reference" => "#p" },
          "contained" => [{ "resourceType" => "Patient", "id" => "p" }]
        }
        expect { described_class.parse(expression) }.not_to raise_error
        expect(check(expression, resource)).to be_nil
        # No contained resources: nothing to decide, so it is answered.
        expect(check(expression, { "resourceType" => "Observation", "status" => "final" })).to be(true)
      end
    end

    describe "Observation" do
      it "obs-6: dataAbsentReason.empty() or value.empty()" do
        expression = "dataAbsentReason.empty() or value.empty()"
        expect(check(expression, observation)).to be(true)
        expect(check(expression, { "resourceType" => "Observation", "dataAbsentReason" => { "text" => "unknown" } })).to be(true)
        expect(check(expression, observation.merge("dataAbsentReason" => { "text" => "unknown" }))).to be(false)
        both = { "resourceType" => "Observation", "valueString" => "x", "dataAbsentReason" => { "text" => "unknown" } }
        expect(check(expression, both)).to be(false)
      end

      it "obs-7: value.empty() or component.code.where(coding.intersect(%resource.code.coding).exists()).empty()" do
        expression = "value.empty() or component.code.where(coding.intersect(%resource.code.coding).exists()).empty()"
        different = { "code" => { "coding" => [{ "system" => "http://loinc.org", "code" => "8462-4" }] }, "valueQuantity" => { "value" => 80 } }
        same = { "code" => { "coding" => [{ "code" => "8480-6", "system" => "http://loinc.org" }] }, "valueQuantity" => { "value" => 120 } }
        expect(check(expression, observation)).to be(true)
        expect(check(expression, observation.merge("component" => [different]))).to be(true)
        expect(check(expression, observation.merge("component" => [different, same]))).to be(false)
        expect(check(expression, observation.except("valueQuantity").merge("component" => [same]))).to be(true)
      end

      it "obs-3: low.exists() or high.exists() or text.exists()" do
        expression = "low.exists() or high.exists() or text.exists()"
        expect(check(expression, { "low" => { "value" => 1 } })).to be(true)
        expect(check(expression, { "type" => { "text" => "normal" } })).to be(false)
      end

      it "vs-2 (vital signs): (component.empty() and hasMember.empty()) implies (dataAbsentReason.exists() or value.exists())" do
        expression = "(component.empty() and hasMember.empty()) implies (dataAbsentReason.exists() or value.exists())"
        expect(check(expression, observation)).to be(true)
        expect(check(expression, observation.except("valueQuantity"))).to be(false)
        expect(check(expression, observation.except("valueQuantity").merge("hasMember" => [{ "reference" => "Observation/1" }]))).to be(true)
      end

      it "vs-1: ($this as dateTime).toString().length() >= 8 needs the element type" do
        expression = "($this as dateTime).toString().length() >= 8"
        expect(check(expression, "2020-01-01")).to be_nil
        expect(check(expression, described_class.primitive("2020-01-01", type: "dateTime"))).to be(true)
        expect(check(expression, described_class.primitive("2020", type: "dateTime"))).to be(false)
        expect(check(expression, { "start" => "2020" })).to be(true)
      end
    end

    describe "pat-1: name.exists() or telecom.exists() or address.exists() or organization.exists()" do
      let(:expression) { "name.exists() or telecom.exists() or address.exists() or organization.exists()" }

      it "is satisfied when any contact detail is present" do
        expect(check(expression, { "name" => { "family" => "Yamada" } })).to be(true)
        expect(check(expression, { "organization" => { "reference" => "Organization/1" } })).to be(true)
      end

      it "is violated when none is present" do
        expect(check(expression, { "relationship" => [{ "text" => "mother" }] })).to be(false)
      end
    end

    describe "per-1: start.hasValue().not() or end.hasValue().not() or (start <= end)" do
      let(:expression) { "start.hasValue().not() or end.hasValue().not() or (start <= end)" }

      it "is satisfied by ordered or open periods" do
        expect(check(expression, { "start" => "2020-01-01", "end" => "2020-01-02" })).to be(true)
        expect(check(expression, { "start" => "2020-01-01", "end" => "2020-01-01" })).to be(true)
        expect(check(expression, { "start" => "2020-01-01" })).to be(true)
        expect(check(expression, { "end" => "2020-01-01" })).to be(true)
        expect(check(expression, { "start" => "2020-01-01T10:00:00+09:00", "end" => "2020-01-01T02:00:00Z" })).to be(true)
        expect(check(expression, { "start" => "2020-01-01T09:00:00.000+09:00", "end" => "2020-01-01T09:00:00+09:00" })).to be(true)
      end

      it "is violated when start is after end" do
        expect(check(expression, { "start" => "2020-01-02", "end" => "2020-01-01" })).to be(false)
        expect(check(expression, { "start" => "2020-01-01T12:00:00+09:00", "end" => "2020-01-01T02:00:00Z" })).to be(false)
        expect(check(expression, { "start" => "2021", "end" => "2020-06-01" })).to be(false)
      end

      it "is not a violation when precision makes the comparison empty" do
        expect(check(expression, { "start" => "2020", "end" => "2020-06-01" })).to be(true)
        expect(check(expression, { "start" => "2020-06-01", "end" => "2020-06" })).to be(true)
      end

      it "is undecided rather than violated when a date and a dateTime are within a day" do
        expect(check(expression, { "start" => "2020-06-02", "end" => "2020-06-01T23:00:00-05:00" })).to be_nil
      end
    end

    describe "ref-1" do
      let(:expression) do
        "reference.startsWith('#').not() or (reference.substring(1).trace('url') in %rootResource.contained.id.trace('ids'))"
      end
      let(:root) { { "resourceType" => "Observation", "contained" => [{ "resourceType" => "Patient", "id" => "p1" }] } }

      it "is satisfied by external references and resolvable contained references" do
        expect(check(expression, { "reference" => "Patient/1" }, resource: root)).to be(true)
        expect(check(expression, { "reference" => "#p1" }, resource: root)).to be(true)
        expect(check(expression, { "display" => "someone" }, resource: root)).to be(true)
      end

      it "is violated by a contained reference with no target" do
        expect(check(expression, { "reference" => "#missing" }, resource: root)).to be(false)
        expect(check(expression, { "reference" => "#p1" }, resource: { "resourceType" => "Observation" })).to be(false)
      end

      it "uses root_resource when the node sits in a contained resource" do
        contained = root["contained"].first
        expect(check(expression, { "reference" => "#p1" }, resource: contained, root_resource: root)).to be(true)
        expect(check(expression, { "reference" => "#p1" }, resource: contained)).to be(false)
      end
    end

    describe "Questionnaire" do
      it "que-1" do
        expression = "(type='group' implies item.empty().not()) and (type.trace('type')='display' implies item.trace('item').empty())"
        child = { "linkId" => "1.1", "type" => "string" }
        expect(check(expression, { "linkId" => "1", "type" => "group", "item" => [child] })).to be(true)
        expect(check(expression, { "linkId" => "1", "type" => "display" })).to be(true)
        expect(check(expression, { "linkId" => "1", "type" => "string" })).to be(true)
        expect(check(expression, { "linkId" => "1", "type" => "group" })).to be(false)
        expect(check(expression, { "linkId" => "1", "type" => "display", "item" => [child] })).to be(false)
      end

      it "que-2: descendants().linkId.isDistinct()" do
        expression = "descendants().linkId.isDistinct()"
        questionnaire = {
          "resourceType" => "Questionnaire",
          "item" => [{ "linkId" => "1", "type" => "group", "item" => [{ "linkId" => "1.1", "type" => "string" }] }, { "linkId" => "2", "type" => "string" }]
        }
        expect(check(expression, questionnaire)).to be(true)
        questionnaire["item"][0]["item"][0]["linkId"] = "2"
        expect(check(expression, questionnaire)).to be(false)
      end

      it "que-3: type!='display' or code.empty()" do
        expression = "type!='display' or code.empty()"
        expect(check(expression, { "type" => "string", "code" => [{ "code" => "x" }] })).to be(true)
        expect(check(expression, { "type" => "display" })).to be(true)
        expect(check(expression, { "type" => "display", "code" => [{ "code" => "x" }] })).to be(false)
      end

      it "que-4: answerOption.empty() or answerValueSet.empty()" do
        expression = "answerOption.empty() or answerValueSet.empty()"
        expect(check(expression, { "answerOption" => [{ "valueString" => "a" }] })).to be(true)
        expect(check(expression, { "answerOption" => [{ "valueString" => "a" }], "answerValueSet" => "http://x" })).to be(false)
      end

      it "que-5" do
        expression = "(type ='choice' or type = 'open-choice' or type = 'decimal' or type = 'integer' or type = 'date' or " \
                     "type = 'dateTime' or type = 'time' or type = 'string' or type = 'quantity') or " \
                     "(answerValueSet.empty() and answerOption.empty())"
        expect(check(expression, { "type" => "choice", "answerOption" => [{ "valueString" => "a" }] })).to be(true)
        expect(check(expression, { "type" => "boolean" })).to be(true)
        expect(check(expression, { "type" => "boolean", "answerOption" => [{ "valueString" => "a" }] })).to be(false)
      end

      it "que-6: type!='display' or (required.empty() and repeats.empty())" do
        expression = "type!='display' or (required.empty() and repeats.empty())"
        expect(check(expression, { "type" => "display" })).to be(true)
        expect(check(expression, { "type" => "string", "required" => true })).to be(true)
        expect(check(expression, { "type" => "display", "required" => false })).to be(false)
      end

      it "que-7: operator = 'exists' implies (answer is Boolean)" do
        expression = "operator = 'exists' implies (answer is Boolean)"
        expect(check(expression, { "question" => "1", "operator" => "exists", "answerBoolean" => true })).to be(true)
        expect(check(expression, { "question" => "1", "operator" => "=", "answerString" => "a" })).to be(true)
        expect(check(expression, { "question" => "1", "operator" => "exists", "answerString" => "a" })).to be(false)
        expect(check(expression, { "question" => "1", "operator" => "exists", "answerCoding" => { "code" => "a" } })).to be(false)
      end

      it "que-8: (type!='group' and type!='display') or initial.empty()" do
        expression = "(type!='group' and type!='display') or initial.empty()"
        expect(check(expression, { "type" => "string", "initial" => [{ "valueString" => "a" }] })).to be(true)
        expect(check(expression, { "type" => "group", "initial" => [{ "valueString" => "a" }] })).to be(false)
      end

      it "que-10" do
        expression = "(type in ('boolean' | 'decimal' | 'integer' | 'string' | 'text' | 'url' | 'open-choice')) or maxLength.empty()"
        expect(check(expression, { "type" => "string", "maxLength" => 10 })).to be(true)
        expect(check(expression, { "type" => "date" })).to be(true)
        expect(check(expression, { "type" => "date", "maxLength" => 10 })).to be(false)
      end

      it "que-12: enableWhen.count() > 2 implies enableBehavior.exists()" do
        expression = "enableWhen.count() > 2 implies enableBehavior.exists()"
        conditions = Array.new(3) { |i| { "question" => i.to_s, "operator" => "exists", "answerBoolean" => true } }
        expect(check(expression, { "enableWhen" => conditions.first(2) })).to be(true)
        expect(check(expression, { "enableWhen" => conditions, "enableBehavior" => "all" })).to be(true)
        expect(check(expression, { "enableWhen" => conditions })).to be(false)
      end

      it "que-13: repeats=true or initial.count() <= 1" do
        expression = "repeats=true or initial.count() <= 1"
        initial = [{ "valueString" => "a" }, { "valueString" => "b" }]
        expect(check(expression, { "repeats" => true, "initial" => initial })).to be(true)
        expect(check(expression, { "initial" => initial.first(1) })).to be(true)
        expect(check(expression, { "repeats" => false, "initial" => initial })).to be(false)
        # Without `repeats`, `{} = true` is empty and `{} or false` is empty:
        # an empty result is "not a violation" by this API's contract.
        expect(check(expression, { "initial" => initial })).to be(true)
      end

      it "qrs-1: (answer.exists() and item.exists()).not()" do
        expression = "(answer.exists() and item.exists()).not()"
        expect(check(expression, { "linkId" => "1", "answer" => [{ "valueString" => "a" }] })).to be(true)
        expect(check(expression, { "linkId" => "1", "answer" => [{ "valueString" => "a" }], "item" => [{ "linkId" => "1.1" }] })).to be(false)
      end
    end

    describe "other resources" do
      it "app-3" do
        expression = "(start.exists() and end.exists()) or (status in ('proposed' | 'cancelled' | 'waitlist'))"
        expect(check(expression, { "status" => "booked", "start" => "2020-01-01T10:00:00Z", "end" => "2020-01-01T11:00:00Z" })).to be(true)
        expect(check(expression, { "status" => "proposed" })).to be(true)
        expect(check(expression, { "status" => "booked" })).to be(false)
      end

      it "app-4 (type-prefixed paths)" do
        expression = "Appointment.cancelationReason.exists() implies (Appointment.status='no-show' or Appointment.status='cancelled')"
        appointment = { "resourceType" => "Appointment", "status" => "cancelled", "cancelationReason" => { "text" => "x" } }
        expect(check(expression, appointment)).to be(true)
        expect(check(expression, appointment.merge("status" => "booked"))).to be(false)
        expect(check(expression, appointment.except("cancelationReason").merge("status" => "booked"))).to be(true)
      end

      it "con-4 (choice abatement[x])" do
        expression = "abatement.empty() or clinicalStatus.coding.where(system='http://terminology.hl7.org/CodeSystem/condition-clinical' and " \
                     "(code='resolved' or code='remission' or code='inactive')).exists()"
        status = ->(code) { { "coding" => [{ "system" => "http://terminology.hl7.org/CodeSystem/condition-clinical", "code" => code }] } }
        expect(check(expression, { "clinicalStatus" => status.call("active") })).to be(true)
        expect(check(expression, { "clinicalStatus" => status.call("resolved"), "abatementDateTime" => "2020-01-01" })).to be(true)
        expect(check(expression, { "clinicalStatus" => status.call("active"), "abatementDateTime" => "2020-01-01" })).to be(false)
        expect(check(expression, { "abatementString" => "last year" })).to be(false)
      end

      it "con-3 (select with $this)" do
        expression = "clinicalStatus.exists() or verificationStatus.coding.where(system='http://terminology.hl7.org/CodeSystem/condition-ver-status' " \
                     "and code = 'entered-in-error').exists() or category.select($this='problem-list-item').empty()"
        expect(check(expression, { "resourceType" => "Condition" })).to be(true)
        expect(check(expression, { "clinicalStatus" => { "text" => "active" } })).to be(true)
      end

      it "cmp-1 / cmp-2 (Composition.section)" do
        expect(check("text.exists() or entry.exists() or section.exists()", { "title" => "x" })).to be(false)
        expect(check("text.exists() or entry.exists() or section.exists()", { "entry" => [{ "reference" => "Observation/1" }] })).to be(true)
        expect(check("emptyReason.empty() or entry.empty()", { "emptyReason" => { "text" => "nil" } })).to be(true)
        expect(check("emptyReason.empty() or entry.empty()", { "emptyReason" => { "text" => "nil" }, "entry" => [{ "reference" => "x" }] })).to be(false)
      end

      it "Task inv-1: lastModified.exists().not() or authoredOn.exists().not() or lastModified >= authoredOn" do
        expression = "lastModified.exists().not() or authoredOn.exists().not() or lastModified >= authoredOn"
        expect(check(expression, { "authoredOn" => "2020-01-01T00:00:00Z", "lastModified" => "2020-01-02T00:00:00Z" })).to be(true)
        expect(check(expression, { "authoredOn" => "2020-01-03T00:00:00Z", "lastModified" => "2020-01-02T00:00:00Z" })).to be(false)
        expect(check(expression, { "authoredOn" => "2020-01-03T00:00:00Z" })).to be(true)
      end

      it "rng-2: low.empty() or high.empty() or (low <= high)" do
        expression = "low.empty() or high.empty() or (low <= high)"
        quantity = ->(value, code) { { "value" => value, "system" => "http://unitsofmeasure.org", "code" => code } }
        expect(check(expression, { "low" => quantity.call(1, "mg"), "high" => quantity.call(2, "mg") })).to be(true)
        expect(check(expression, { "low" => quantity.call(3, "mg"), "high" => quantity.call(2, "mg") })).to be(false)
        expect(check(expression, { "low" => quantity.call(3, "mg") })).to be(true)
        expect(check(expression, { "low" => quantity.call(3, "mg"), "high" => quantity.call(2, "g") })).to be_nil
        expect(check(expression, { "low" => { "value" => 3 }, "high" => { "value" => 2 } })).to be_nil
      end

      it "bdl-7 (select with & and isDistinct)" do
        expression = "(type = 'history') or entry.where(fullUrl.exists()).select(fullUrl&resource.meta.versionId).isDistinct()"
        entry = ->(url, version) { { "fullUrl" => url, "resource" => { "resourceType" => "Patient", "meta" => { "versionId" => version } } } }
        expect(check(expression, { "type" => "collection", "entry" => [entry.call("urn:a", "1"), entry.call("urn:a", "2")] })).to be(true)
        expect(check(expression, { "type" => "collection", "entry" => [entry.call("urn:a", "1"), entry.call("urn:a", "1")] })).to be(false)
        expect(check(expression, { "type" => "history", "entry" => [entry.call("urn:a", "1"), entry.call("urn:a", "1")] })).to be(true)
      end

      it "bdl-3 (all with %resource)" do
        expression = "entry.all(request.exists() = (%resource.type = 'batch' or %resource.type = 'transaction' or %resource.type = 'history'))"
        with_request = { "request" => { "method" => "GET", "url" => "Patient" } }
        expect(check(expression, { "resourceType" => "Bundle", "type" => "batch", "entry" => [with_request] })).to be(true)
        expect(check(expression, { "resourceType" => "Bundle", "type" => "searchset", "entry" => [with_request] })).to be(false)
        expect(check(expression, { "resourceType" => "Bundle", "type" => "batch", "entry" => [{ "fullUrl" => "urn:a" }] })).to be(false)
      end

      it "cnt-3 (Count)" do
        expression = "(code.exists() or value.empty()) and (system.empty() or system = %ucum) and (code.empty() or code = '1') and " \
                     "(value.empty() or value.hasValue().not() or value.toString().contains('.').not())"
        count = { "value" => 3, "system" => "http://unitsofmeasure.org", "code" => "1" }
        expect(check(expression, count)).to be(true)
        expect(check(expression, count.merge("value" => 3.5))).to be(false)
        expect(check(expression, count.merge("code" => "mg"))).to be(false)
      end

      it "ras-2: probability is decimal implies (probability as decimal) <= 100" do
        expression = "probability is decimal implies (probability as decimal) <= 100"
        expect(check(expression, { "probabilityDecimal" => 50 })).to be(true)
        expect(check(expression, { "probabilityDecimal" => 150.5 })).to be(false)
        expect(check(expression, { "probabilityRange" => { "low" => { "value" => 1 } } })).to be(true)
        expect(check(expression, { "outcome" => { "text" => "x" } })).to be(true)
      end

      it "sdf-8a (replaceMatches, tail, startsWith with %resource)" do
        expression = "(%resource.kind = 'logical' or element.first().path.startsWith(%resource.type)) and (element.tail().empty() or " \
                     "element.tail().all(path.startsWith(%resource.differential.element.first().path.replaceMatches('\\\\..*','')&'.')))"
        definition = lambda do |paths|
          differential = { "element" => paths.map { |path| { "path" => path } } }
          { "resourceType" => "StructureDefinition", "kind" => "resource", "type" => "Patient", "differential" => differential }
        end
        good = definition.call(%w[Patient Patient.name])
        bad = definition.call(%w[Patient Observation.code])
        expect(check(expression, good["differential"], resource: good)).to be(true)
        expect(check(expression, bad["differential"], resource: bad)).to be(false)
      end
    end
  end
end
