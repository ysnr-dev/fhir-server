require "rails_helper"

RSpec.describe Fhir::Structure do
  def errors(resource)
    described_class.call(resource).errors.map { |e| [e[:code], e[:diagnostics]] }
  end

  def patient(**elements)
    { "resourceType" => "Patient" }.merge(elements.transform_keys(&:to_s))
  end

  it "has an entry for every registered resource type, and for every type the entries name" do
    table = described_class.table
    missing = Fhir::ResourceRegistry.types - table.keys
    expect(missing).to be_empty, "run `bin/rails fhir_r4:vendor_structure` -- no structure for: #{missing.join(', ')}"

    named = table.values.flat_map(&:values).map { |shape| shape.delete_suffix("[]") }.uniq
    expect(named - table.keys - described_class::PRIMITIVES.keys).to eq(["Resource"])
  end

  it "accepts a resource using every kind of shape" do
    resource = patient(
      active: true, birthDate: "1970-01-01", _birthDate: { "extension" => [{ "url" => "u", "valueDecimal" => 1 }] },
      multipleBirthInteger: 2,
      name: [{ "family" => "山田", "given" => [nil, "太郎"], "_given" => [{ "id" => "g" }, nil] }],
      contact: [{ "name" => { "text" => "x" } }],
      contained: [{ "resourceType" => "Organization", "name" => "x" }, { "resourceType" => "Basic", "code" => "?" }]
    )

    expect(errors(resource)).to be_empty
  end

  {
    "an object where an array belongs" => [{ name: { "family" => "x" } }, "structure", "Patient.name must be an array"],
    "a string where an array belongs" => [{ name: "abc" }, "structure", "Patient.name must be an array"],
    "an array where one value belongs" => [{ gender: ["male"] }, "value", "Patient.gender must be a string"],
    "a primitive in an array of objects" => [{ telecom: ["x"] }, "structure", "Patient.telecom[0] must be a ContactPoint object"],
    "null in an array of objects" => [{ telecom: [nil] }, "structure", "Patient.telecom[0] must be a ContactPoint object"],
    "an array in place of an object" => [{ maritalStatus: [] }, "structure", "Patient.maritalStatus must be a CodeableConcept object"],
    "a malformed backbone element" => [{ contact: [1] }, "structure", "Patient.contact[0] must be an object"],
    "an error inside a datatype" => [{ name: [{ "given" => "太郎" }] }, "structure", "Patient.name[0].given must be an array"],
    "a string for a boolean" => [{ active: "true" }, "value", "Patient.active must be a boolean"],
    "a fraction for an integer" => [{ multipleBirthInteger: 1.5 }, "value", "Patient.multipleBirthInteger must be an integer"],
    "a string for a decimal" => [
      { extension: [{ "url" => "u", "valueDecimal" => "1" }] }, "value", "Patient.extension[0].valueDecimal must be a number"
    ],
    "a malformed primitive extension" => [{ _birthDate: "x" }, "structure", "Patient._birthDate must be an object"],
    "a malformed repeated primitive extension" => [
      { name: [{ "_given" => { "id" => "g" } }] }, "structure", "Patient.name[0]._given must be an array"
    ],
    "a contained non-resource" => [{ contained: ["x"] }, "structure", "Patient.contained[0] must be a resource object"],
    "a contained resource without a type" => [
      { contained: [{}] }, "structure", "Patient.contained[0].resourceType must be the name of a resource type"
    ],
    "an error inside a contained resource" => [
      { contained: [{ "resourceType" => "Organization", "name" => 1 }] }, "value", "Patient.contained[0].name must be a string"
    ],
    "U+0000 in an element" => [
      { gender: "ma\u0000le" }, "value", "Patient.gender contains characters that are not valid text"
    ],
    "U+0000 in an element FHIR does not define" => [
      { foo: [{ "bar" => "\u0000" }] }, "value", "Patient.foo[0].bar contains characters that are not valid text"
    ],
    "bytes that are not UTF-8" => [{ gender: "\xFF" }, "value", "Patient.gender contains characters that are not valid text"]
  }.each do |what, (elements, code, message)|
    it "reports #{what}" do
      expect(errors(patient(**elements))).to eq([[code, message]])
    end
  end

  it "follows elements that reuse another element's definition" do
    questionnaire = { "resourceType" => "Questionnaire", "item" => [{ "item" => [{ "item" => "x" }] }] }

    expect(errors(questionnaire)).to eq([["structure", "Questionnaire.item[0].item[0].item must be an array"]])
  end

  it "leaves unknown elements, null elements and formats to the other checks" do
    expect(errors(patient(name: nil, birthDate: "not a date", foo: "bar"))).to be_empty
  end
end
