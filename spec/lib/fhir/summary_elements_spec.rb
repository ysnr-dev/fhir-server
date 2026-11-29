require "rails_helper"

RSpec.describe Fhir::SummaryElements do
  it "has a table for every registered resource type" do
    missing = Fhir::ResourceRegistry.types.reject { |type| described_class.known_type?(type) }

    expect(missing).to be_empty, "run `bin/rails fhir_r4:vendor_summary` -- no summary table for: #{missing.join(', ')}"
  end

  it "keeps only the isSummary elements and always keeps resourceType" do
    patient = {
      "resourceType" => "Patient",
      "id" => "p1",
      "meta" => { "versionId" => "1" },
      "text" => { "status" => "generated", "div" => "<div>...</div>" },
      "extension" => [{ "url" => "http://example.org/ext", "valueString" => "x" }],
      "name" => [{ "family" => "山田" }],
      "gender" => "male",
      "maritalStatus" => { "text" => "married" },
      "contact" => [{ "name" => { "family" => "山田" } }]
    }

    expect(described_class.slice(patient).keys).to contain_exactly("resourceType", "id", "meta", "name", "gender")
  end

  it "matches choice types by their typed key and keeps primitive-extension siblings" do
    patient = {
      "resourceType" => "Patient",
      "deceasedDateTime" => "2026-01-01",
      "_birthDate" => { "extension" => [{ "url" => "http://example.org/ext", "valueString" => "x" }] },
      # multipleBirth[x] is not a summary element; "deceased" alone is not a choice key.
      "multipleBirthBoolean" => true,
      "deceased" => "bogus"
    }

    expect(described_class.slice(patient).keys).to contain_exactly("resourceType", "deceasedDateTime", "_birthDate")
  end

  it "narrows backbone elements to their summary children, entry by entry" do
    observation = {
      "resourceType" => "Observation",
      "status" => "final",
      "referenceRange" => [{ "text" => "normal" }],
      "component" => [
        { "code" => { "text" => "systolic" }, "valueQuantity" => { "value" => 120 }, "interpretation" => [{ "text" => "N" }] },
        { "code" => { "text" => "diastolic" }, "valueQuantity" => { "value" => 80 }, "referenceRange" => [{ "text" => "x" }] }
      ]
    }

    shaped = described_class.slice(observation)

    expect(shaped.keys).to contain_exactly("resourceType", "status", "component")
    expect(shaped["component"].map(&:keys)).to all(contain_exactly("code", "valueQuantity"))
    expect(observation["component"].first).to have_key("interpretation")
  end

  it "drops a non-summary backbone even when its children are marked summary" do
    provenance = {
      "resourceType" => "Provenance",
      "recorded" => "2026-01-01T00:00:00Z",
      "agent" => [{ "who" => { "reference" => "Practitioner/1" } }]
    }

    expect(described_class.slice(provenance).keys).to contain_exactly("resourceType", "recorded")
  end

  it "returns nil for a type it has no table for" do
    expect(described_class.slice("resourceType" => "Basic", "id" => "b1")).to be_nil
  end
end
