require "rails_helper"

RSpec.describe "Profile variants claimed in meta.profile", type: :request do
  let(:common) { "http://jpfhir.jp/fhir/core/StructureDefinition/JP_Observation_Common" }
  let(:lab) { "http://jpfhir.jp/fhir/core/StructureDefinition/JP_Observation_LabResult" }

  def create_patient
    post "/Patient", params: valid_patient_payload, as: :json
    JSON.parse(response.body)["id"]
  end

  def profile_of(response)
    JSON.parse(response.body).dig("meta", "profile")
  end

  it "stores a claimed variant, renders it instead of the default, and drops it when an update omits it" do
    patient_id = create_patient
    payload = valid_observation_payload(subject_id: patient_id)

    post "/Observation", params: payload.merge("meta" => { "profile" => [lab] }), as: :json
    expect(response).to have_http_status(:created), response.body
    expect(profile_of(response)).to eq([lab])
    id = JSON.parse(response.body)["id"]

    get "/Observation/#{id}"
    expect(profile_of(response)).to eq([lab])

    get "/Observation?_id=#{id}"
    expect(JSON.parse(response.body)["entry"].first.dig("resource", "meta", "profile")).to eq([lab])

    put "/Observation/#{id}", params: payload.merge("id" => id), as: :json
    expect(profile_of(response)).to eq([common])

    get "/Observation/#{id}/_history/1"
    expect(profile_of(response)).to eq([lab])
  end

  it "ignores a claim to the default, to another type's profile, or to an unknown URL" do
    patient_id = create_patient
    claims = [common, "http://jpfhir.jp/fhir/core/StructureDefinition/JP_Patient", "http://example.org/StructureDefinition/x"]

    post "/Observation", params: valid_observation_payload(subject_id: patient_id).merge("meta" => { "profile" => claims }),
                         as: :json

    expect(profile_of(response)).to eq([common])
  end

  it "validates against the claimed variant on $validate, and against the default without a claim" do
    patient_id = create_patient
    payload = valid_observation_payload(subject_id: patient_id)
    errors = lambda do
      JSON.parse(response.body)["issue"].select { |issue| issue["severity"] == "error" }
    end

    post "/Observation/$validate", params: payload, as: :json
    expect(errors.call).to be_empty

    # The helper payload is a JP_Observation_Common, not a conformant lab result
    # (the lab profile fixes the category and requires a specimen).
    post "/Observation/$validate", params: payload.merge("meta" => { "profile" => [lab] }), as: :json
    expect(errors.call).not_to be_empty
  end

  it "blocks a write that violates the claimed variant in enforce mode" do
    patient_id = create_patient
    payload = valid_observation_payload(subject_id: patient_id)

    with_profile_mode(:enforce) do
      post "/Observation", params: payload, as: :json
      expect(response).to have_http_status(:created), response.body

      post "/Observation", params: payload.merge("meta" => { "profile" => [lab] }), as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it "advertises the variants as supportedProfile in the CapabilityStatement" do
    get "/metadata"

    resources = JSON.parse(response.body)["rest"].first["resource"].index_by { |r| r["type"] }
    expect(resources["Observation"]["profile"]).to eq(common)
    expect(resources["Observation"]["supportedProfile"]).to include(lab)
    expect(resources["ImagingStudy"]["supportedProfile"])
      .to eq(["http://jpfhir.jp/fhir/core/StructureDefinition/JP_ImagingStudy_Endoscopy"])
    expect(resources["Patient"]).not_to have_key("supportedProfile")
  end

  it "has every registered variant vendored" do
    missing = Fhir::ResourceRegistry.types.flat_map { |type| Fhir::ResourceRegistry.profile_variants(type) }
                                    .reject { |url| Fhir::Profile::DefinitionStore.known_profile?(url) }

    expect(missing).to be_empty, "run `bin/rails jp_core:vendor` -- not vendored: #{missing.join(', ')}"
  end
end
