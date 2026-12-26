require "rails_helper"

# system/ and user/ tokens see every patient, but only the types they were
# granted. The scope check on the URL covers one type; these are the ways a
# request can reach another.
RSpec.describe "type-limited scopes", type: :request do
  around { |example| with_fhir_auth { example.run } }

  let(:admin) { bearer_header(issue_access_token(scopes: "system/*.*")) }

  def create_resource(path, payload)
    post path, params: payload.to_json, headers: admin.merge("CONTENT_TYPE" => "application/json")
    expect(response).to have_http_status(:created), "setup failed for #{path}: #{response.body}"
    JSON.parse(response.body)["id"]
  end

  let!(:patient) { create_resource("/Patient", valid_patient_payload) }
  let!(:practitioner) { create_resource("/Practitioner", valid_practitioner_payload) }
  let!(:observation) { create_resource("/Observation", valid_observation_payload(subject_id: patient)) }
  let!(:condition) { create_resource("/Condition", valid_condition_payload(subject_id: patient)) }

  def user_token(scopes)
    client, = OauthClient.register(
      name: "spec-ehr-#{SecureRandom.hex(4)}", scopes: scopes, redirect_uris: "https://app.example/cb", client_type: "public"
    )
    _record, raw = AccessToken.issue(client, scopes: scopes.split, practitioner_id: practitioner)
    raw
  end

  def types
    JSON.parse(response.body)["entry"].map { |entry| entry["resource"]["resourceType"] }.uniq
  end

  { "system/" => ->(spec, scopes) { spec.issue_access_token(scopes: scopes) },
    "user/" => ->(spec, scopes) { spec.user_token(scopes) } }.each do |family, issue|
    describe "#{family} token" do
      define_method(:header) { |*grants| bearer_header(issue.call(self, grants.map { |g| "#{family}#{g}" }.join(" "))) }

      it "limits $everything to the granted types" do
        get "/Patient/#{patient}/$everything", headers: header("Patient.read")
        expect(types).to eq(%w[Patient])

        get "/Patient/#{patient}/$everything", headers: header("Patient.read", "Observation.read")
        expect(types).to contain_exactly("Patient", "Observation")

        get "/Patient/#{patient}/$everything", headers: header("*.read")
        expect(types).to contain_exactly("Patient", "Observation", "Condition")
      end

      it "limits _include and _revinclude to the granted types" do
        get "/Patient?_revinclude=Condition:subject&_revinclude=Observation:subject",
            headers: header("Patient.read", "Observation.read")
        expect(types).to contain_exactly("Patient", "Observation")

        get "/Observation?_include=Observation:subject", headers: header("Observation.read")
        expect(types).to eq(%w[Observation])
      end

      it "answers 403 to a chain or _has through a type outside the scopes" do
        get "/Observation?subject.family=x", headers: header("Observation.read")
        expect(response).to have_http_status(:forbidden)
        expect(JSON.parse(response.body)["issue"].first["diagnostics"]).to include("Patient")

        ["/Patient?_has:Condition:patient:code=J20.9", "/Patient/$count-by?by=gender&_has:Condition:patient:code=J20.9",
         "/Patient/_history?_has:Condition:patient:code=J20.9"].each do |path|
          get path, headers: header("Patient.read")
          expect(response).to have_http_status(:forbidden), "#{path}: #{response.status}"
        end
      end

      it "allows them once the type is granted" do
        get "/Patient?_has:Condition:patient:code=J20.9", headers: header("Patient.read", "Condition.read")

        expect(response).to have_http_status(:ok)
        expect(types).to eq(%w[Patient])
      end

      it "applies the same limits to Bundle GET entries" do
        bundle = { resourceType: "Bundle", type: "batch", entry: [
          { request: { method: "GET", url: "Patient?_revinclude=Condition:subject" } },
          { request: { method: "GET", url: "Patient?_has:Condition:patient:code=J20.9" } }
        ] }
        post "/", params: bundle.to_json, headers: header("Patient.read").merge("CONTENT_TYPE" => "application/json")

        first, second = JSON.parse(response.body)["entry"]
        expect(first["resource"]["entry"].map { |e| e["resource"]["resourceType"] }).to eq(%w[Patient])
        expect(second["response"]["status"]).to start_with("403")
      end

      it "does not let write criteria or conditional references probe another type" do
        write = header("Observation.write").merge("CONTENT_TYPE" => "application/json")

        delete "/Observation?subject.family=x", headers: write
        expect(response).to have_http_status(:forbidden)

        payload = valid_observation_payload(subject_id: "x").merge("subject" => { "reference" => "Patient?gender=male" })
        bundle = { resourceType: "Bundle", type: "transaction",
                   entry: [{ resource: payload, request: { method: "POST", url: "Observation" } }] }
        post "/", params: bundle.to_json, headers: write
        expect(response).to have_http_status(:forbidden)
        expect(Observation.count).to eq(1)
      end
    end
  end

  it "holds patient/ tokens to the same rule for chains and _has" do
    get "/Patient?_has:Condition:patient:code=J20.9",
        headers: bearer_header(issue_patient_token(patient_id: patient, scopes: "patient/Patient.read"))

    expect(response).to have_http_status(:forbidden)
  end
end
