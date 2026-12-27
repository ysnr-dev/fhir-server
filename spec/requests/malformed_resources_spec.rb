require "rails_helper"

# A resource that is JSON but not shaped like FHIR is the client's error on
# every way in, and is never stored.
RSpec.describe "Malformed resources", type: :request do
  let(:malformed) { valid_patient_payload.merge("name" => "abc") }

  def issues
    JSON.parse(response.body)["issue"].map { |issue| issue.slice("severity", "code", "diagnostics", "expression") }
  end

  let(:name_issue) do
    { "severity" => "error", "code" => "structure", "diagnostics" => "Patient.name must be an array",
      "expression" => ["Patient.name"] }
  end

  it "rejects a create" do
    post "/Patient", params: malformed, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(issues).to eq([name_issue])
    expect(Patient.count).to eq(0)
  end

  it "rejects what the validators would have let through to storage" do
    post "/Patient", params: valid_patient_payload.merge("telecom" => ["x"]), as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(issues.first["expression"]).to eq(["Patient.telecom[0]"])
  end

  it "rejects text the database cannot store" do
    post "/Patient", params: valid_patient_payload.merge("gender" => "male\u0000"), as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(issues.first["code"]).to eq("value")
  end

  it "rejects every registered type" do
    Fhir::ResourceRegistry.types.each do |type|
      post "/#{type}", params: { "resourceType" => type, "meta" => "x" }, as: :json

      expect(response).to have_http_status(:unprocessable_content), "#{type}: #{response.status} #{response.body}"
      expect(issues.first["diagnostics"]).to eq("#{type}.meta must be a Meta object")
    end
  end

  it "does not use up an accession number on a rejected specimen" do
    allow(Fhir::AccessionAssigner).to receive(:assign!)
    post "/Specimen", params: { "resourceType" => "Specimen", "container" => "x" }, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(Fhir::AccessionAssigner).not_to have_received(:assign!)
  end

  context "with a stored patient" do
    let(:id) do
      post "/Patient", params: valid_patient_payload(gender: "male"), as: :json
      JSON.parse(response.body)["id"]
    end

    after { expect(Patient.find(id).version_id).to eq(1) }

    it "rejects an update" do
      put "/Patient/#{id}", params: malformed, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(issues).to eq([name_issue])
    end

    it "rejects a conditional update" do
      put "/Patient?_id=#{id}", params: malformed, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "rejects a patch whose result is malformed" do
      patch "/Patient/#{id}", params: [{ "op" => "add", "path" => "/name", "value" => "abc" }].to_json,
                              headers: { "Content-Type" => "application/json-patch+json" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(issues).to eq([name_issue])
    end
  end

  it "is reported by $validate" do
    post "/Patient/$validate", params: malformed, as: :json

    expect(response).to have_http_status(:ok)
    expect(issues).to eq([name_issue])
  end

  it "rolls back a transaction, pointing at the entry" do
    post "/", params: { "resourceType" => "Bundle", "type" => "transaction", "entry" => [
      { "resource" => valid_patient_payload, "request" => { "method" => "POST", "url" => "Patient" } },
      { "resource" => malformed, "request" => { "method" => "POST", "url" => "Patient" } }
    ] }, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(issues.first["expression"]).to eq(["Bundle.entry[1]", "Patient.name"])
    expect(Patient.count).to eq(0)
  end
end
