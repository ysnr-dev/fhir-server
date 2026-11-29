require "rails_helper"

RSpec.describe Fhir::FieldExtractor do
  describe ".dig_path" do
    let(:resource) { { "subject" => { "reference" => "Patient/1" }, "active" => true } }

    it "returns a top-level value" do
      expect(described_class.dig_path(resource, "active")).to be(true)
    end

    it "digs a dotted path" do
      expect(described_class.dig_path(resource, "subject.reference")).to eq("Patient/1")
    end

    it "is nil-safe on a missing intermediate node" do
      expect(described_class.dig_path(resource, "encounter.reference")).to be_nil
    end

    it "is nil-safe when a step is a non-hash" do
      expect(described_class.dig_path({ "a" => "scalar" }, "a.b")).to be_nil
    end
  end

  describe ".extract" do
    it "returns the raw value at path when there is no transform" do
      expect(described_class.extract({ "status" => "active" }, { path: "status" })).to eq("active")
    end

    it "applies the named transform" do
      expect(described_class.extract({ "authoredOn" => "2026-07-19T10:00:00+09:00" }, { path: "authoredOn", transform: :datetime }))
        .to eq(Time.iso8601("2026-07-19T10:00:00+09:00"))
    end
  end

  describe ".partial_date" do
    it "parses a full date" do
      expect(described_class.partial_date("1985-03-20")).to eq(Date.new(1985, 3, 20))
    end

    it "parses a year-month, defaulting the day to 1" do
      expect(described_class.partial_date("1985-03")).to eq(Date.new(1985, 3, 1))
    end

    it "parses a year, defaulting month and day to 1" do
      expect(described_class.partial_date("1985")).to eq(Date.new(1985, 1, 1))
    end

    it "returns nil for a blank or unparseable value" do
      expect(described_class.partial_date("")).to be_nil
      expect(described_class.partial_date("not-a-date")).to be_nil
    end
  end

  describe ".datetime" do
    it "parses a tz-aware ISO8601 dateTime" do
      expect(described_class.datetime("2026-07-19T09:00:00+09:00")).to eq(Time.iso8601("2026-07-19T09:00:00+09:00"))
    end

    it "stores a partial dateTime as UTC midnight of its first day" do
      expect(described_class.datetime("2026-08-01")).to eq(Time.utc(2026, 8, 1))
      expect(described_class.datetime("2026-08")).to eq(Time.utc(2026, 8, 1))
      expect(described_class.datetime("2026")).to eq(Time.utc(2026, 1, 1))
    end

    it "returns nil for blank or invalid" do
      expect(described_class.datetime(nil)).to be_nil
      expect(described_class.datetime("garbage")).to be_nil
      expect(described_class.datetime(123)).to be_nil
    end
  end

  describe ".coding_code (single CodeableConcept)" do
    it "reads the first coding's code" do
      concept = { "coding" => [{ "code" => "620004422", "display" => "アムロジピン錠5mg" }], "text" => "x" }
      expect(described_class.coding_code(concept)).to eq("620004422")
    end

    it "is nil-safe for nil / no coding" do
      expect(described_class.coding_code(nil)).to be_nil
      expect(described_class.coding_code({ "text" => "x" })).to be_nil
    end
  end

  describe ".concept_list_code (array of CodeableConcepts)" do
    it "reads the first concept's first coding code" do
      concepts = [{ "coding" => [{ "code" => "doctor" }] }]
      expect(described_class.concept_list_code(concepts)).to eq("doctor")
    end

    it "is nil-safe for nil / empty" do
      expect(described_class.concept_list_code(nil)).to be_nil
      expect(described_class.concept_list_code([])).to be_nil
    end
  end

  describe ".concept_text" do
    it "joins concept text and the first coding display" do
      concept = { "coding" => [{ "display" => "血液検査" }], "text" => "検査オーダー" }
      expect(described_class.concept_text(concept)).to eq("検査オーダー 血液検査")
    end

    it "returns nil when both text and display are absent" do
      expect(described_class.concept_text({ "coding" => [{ "code" => "x" }] })).to be_nil
      expect(described_class.concept_text(nil)).to be_nil
    end
  end

  describe "HumanName transforms" do
    let(:names) do
      [
        { "use" => "official", "family" => "山田", "given" => %w[太郎 次郎] },
        { "family" => "ヤマダ", "given" => ["タロウ"] }
      ]
    end

    it "extracts the official family" do
      expect(described_class.official_family(names)).to eq("山田")
    end

    it "space-joins the official given names" do
      expect(described_class.official_given(names)).to eq("太郎 次郎")
    end

    it "falls back to the first name when none is official" do
      expect(described_class.official_family([{ "family" => "佐藤" }])).to eq("佐藤")
    end

    it "collects every representation (incl. kana) into name_text" do
      text = described_class.all_name_representations(names)
      expect(text).to include("山田", "太郎", "次郎", "ヤマダ", "タロウ")
    end

    it "kana-folds every representation and adds the forms without a space for the name search" do
      text = described_class.searchable_names(
        [{ "family" => "山田", "given" => ["太郎"] }, { "text" => "やまだ　ﾀﾛｳ" }, { "family" => "ヤマダ", "given" => ["タロウ"] }]
      )
      # name.text は空白込みで 1 つの表記(「ヤマダ タロウ」)として入る。
      expect(text).to eq("山田 太郎 山田太郎 ヤマダ タロウ ヤマダタロウ ヤマダ タロウ")
      expect(described_class.searchable_names(nil)).to eq("")
    end

    it "is nil/empty-safe" do
      expect(described_class.official_family(nil)).to be_nil
      expect(described_class.official_given(nil)).to eq("")
      expect(described_class.all_name_representations(nil)).to eq("")
    end
  end

  describe ".address_text" do
    it "flattens text/line/city/state/postalCode in order" do
      address = { "text" => "東京都千代田区1-1-1", "line" => ["1-1-1"], "city" => "千代田区", "postalCode" => "100-0001" }
      result = described_class.address_text(address)
      expect(result).to include("東京都千代田区1-1-1", "1-1-1", "千代田区", "100-0001")
    end

    it "returns nil for a blank address" do
      expect(described_class.address_text(nil)).to be_nil
      expect(described_class.address_text({})).to be_nil
    end
  end

  describe ".address_list_text" do
    it "joins every address" do
      addresses = [{ "text" => "東京都千代田区" }, { "text" => "茨城県つくば市" }]
      expect(described_class.address_list_text(addresses)).to eq("東京都千代田区 茨城県つくば市")
    end

    it "returns nil when there is no address" do
      expect(described_class.address_list_text(nil)).to be_nil
      expect(described_class.address_list_text([])).to be_nil
    end
  end

  describe ".phone_digits" do
    it "keeps the digits of every phone and skips other systems" do
      telecoms = [
        { "system" => "phone", "use" => "home", "value" => "03-1234-5678" },
        { "system" => "phone", "use" => "mobile", "value" => "０９０−８７６５−４３２１" },
        { "system" => "email", "value" => "a1@example.com" }
      ]
      expect(described_class.phone_digits(telecoms)).to eq("0312345678 09087654321")
    end

    it "returns nil when there is no phone" do
      expect(described_class.phone_digits([{ "system" => "email", "value" => "a@example.com" }])).to be_nil
    end
  end

  describe ".extract with fallback / with" do
    it "tries the fallback path only when the primary path yields nil" do
      spec = { path: "performedDateTime", fallback: "performedPeriod.start", transform: :datetime }
      point = { "performedDateTime" => "2026-08-28T09:00:00+09:00" }
      period = { "performedPeriod" => { "start" => "2026-08-28T10:00:00+09:00", "end" => "2026-08-28T12:00:00+09:00" } }

      expect(described_class.extract(point, spec)).to eq(Time.iso8601("2026-08-28T09:00:00+09:00"))
      expect(described_class.extract(period, spec)).to eq(Time.iso8601("2026-08-28T10:00:00+09:00"))
      expect(described_class.extract({}, spec)).to be_nil
    end

    it "hands the :with constant to the transform" do
      urls = %w[http://example.org/order-end]
      resource = { "extension" => [
        { "url" => "http://example.org/other", "valueDate" => "2026-01-01" },
        { "url" => "http://example.org/order-end", "valueDate" => "2026-09-30" }
      ] }

      expect(described_class.extract(resource, { path: "extension", transform: :extension_datetime, with: urls }))
        .to eq(Time.utc(2026, 9, 30))
    end
  end

  describe ".contained_practitioner_name_key" do
    it "takes the contained practitioner's name without whitespace" do
      contained = [
        { "resourceType" => "Organization", "name" => "テスト病院" },
        { "resourceType" => "Practitioner", "id" => "practitioner", "name" => [{ "text" => "山田　太郎" }] }
      ]
      expect(described_class.contained_practitioner_name_key(contained)).to eq("山田太郎")
      expect(described_class.contained_practitioner_name_key([contained.last.merge("name" => [{ "text" => "山田 太郎" }])]))
        .to eq("山田太郎")
    end

    it "returns nil when there is no contained practitioner name" do
      expect(described_class.contained_practitioner_name_key(nil)).to be_nil
      expect(described_class.contained_practitioner_name_key([{ "resourceType" => "Practitioner" }])).to be_nil
      expect(described_class.contained_practitioner_name_key([{ "resourceType" => "Practitioner", "name" => [{ "text" => " " }] }]))
        .to be_nil
    end
  end

  describe ".extension_datetime" do
    let(:urls) { %w[http://example.org/a http://example.org/b] }

    it "reads valueDateTime, valueDate or valueInstant from the first matching extension" do
      expect(described_class.extension_datetime([{ "url" => "http://example.org/b", "valueDateTime" => "2026-09-30T18:00:00+09:00" }], urls))
        .to eq(Time.iso8601("2026-09-30T18:00:00+09:00"))
      expect(described_class.extension_datetime([{ "url" => "http://example.org/a", "valueDate" => "2026-09-30" }], urls))
        .to eq(Time.utc(2026, 9, 30))
      expect(described_class.extension_datetime([{ "url" => "http://example.org/a", "valueInstant" => "2026-09-30T00:00:00Z" }], urls))
        .to eq(Time.utc(2026, 9, 30))
    end

    it "returns nil when no extension matches, or the match carries no date" do
      expect(described_class.extension_datetime(nil, urls)).to be_nil
      expect(described_class.extension_datetime([{ "url" => "http://example.org/c", "valueDate" => "2026-09-30" }], urls)).to be_nil
      expect(described_class.extension_datetime([{ "url" => "http://example.org/a", "valueString" => "x" }], urls)).to be_nil
      expect(described_class.extension_datetime(["not-a-hash"], urls)).to be_nil
    end
  end
end
