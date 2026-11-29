require "rails_helper"

RSpec.describe "$count-by", type: :request do
  let(:patient_id) { create_resource("Patient", valid_patient_payload) }
  let(:owner_a) { create_resource("Practitioner", valid_practitioner_payload) }
  let(:owner_b) { create_resource("Practitioner", valid_practitioner_payload) }
  let(:code_system) { "http://example.org/task-code" }

  def create_resource(type, payload)
    post "/#{type}", params: payload, as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  def create_task(owner:, code:, authored:, status: "requested")
    payload = valid_task_payload(for_id: patient_id, owner_id: owner)
              .merge("status" => status, "authoredOn" => authored, "lastModified" => authored)
    payload["code"] = { "coding" => [{ "system" => code_system, "code" => code }] } if code
    payload.delete("code") unless code
    payload.delete("owner") unless owner
    create_resource("Task", payload)
  end

  def count_by(type, **params)
    get "/#{type}/$count-by", params: params
    expect(response).to have_http_status(:ok), response.body
    body = JSON.parse(response.body)
    groups = body["parameter"].select { |p| p["name"] == "group" }.map do |group|
      values = group["part"].reject { |part| part["name"] == "count" }.to_h do |part|
        [part["name"], part.dig("valueCoding", "code") || part.dig("valueReference", "reference") || part["valueString"] || part["valueBoolean"]]
      end
      [values, group["part"].find { |part| part["name"] == "count" }["valueInteger"]]
    end
    [groups, body["parameter"].find { |p| p["name"] == "total" }["valueInteger"]]
  end

  before do
    create_task(owner: owner_a, code: "followup", authored: "2026-10-05T10:00:00+09:00")
    create_task(owner: owner_a, code: "followup", authored: "2026-11-01T00:30:00+09:00")
    create_task(owner: owner_a, code: "document", authored: "2026-11-02T10:00:00+09:00")
    create_task(owner: owner_b, code: "followup", authored: "2026-11-03T10:00:00+09:00", status: "completed")
    create_task(owner: nil, code: nil, authored: "2026-11-04T10:00:00+09:00")
  end

  it "counts by a token, largest group first, with a group for resources that have no value" do
    groups, total = count_by("Task", by: "code")

    expect(total).to eq(5)
    expect(groups).to eq([[{ "code" => "followup" }, 3], [{ "code" => "document" }, 1], [{}, 1]])
  end

  it "counts by two keys and honors the search criteria" do
    groups, total = count_by("Task", by: "owner,code", status: "requested")

    expect(total).to eq(4)
    expect(groups).to contain_exactly(
      [{ "owner" => "Practitioner/#{owner_a}", "code" => "followup" }, 2],
      [{ "owner" => "Practitioner/#{owner_a}", "code" => "document" }, 1],
      [{}, 1]
    )
  end

  it "buckets dates in the local time zone" do
    groups, = count_by("Task", by: "authored-on")
    expect(groups).to eq([[{ "authored-on" => "2026-11" }, 4], [{ "authored-on" => "2026-10" }, 1]])

    groups, = count_by("Task", by: "authored-on", "date-precision" => "day", status: "completed")
    expect(groups).to eq([[{ "authored-on" => "2026-11-03" }, 1]])

    # 2026-11-01T00:30+09:00 は UTC では 10 月。
    groups, = count_by("Task", by: "authored-on", timezone: "+00:00")
    expect(groups).to contain_exactly([{ "authored-on" => "2026-11" }, 3], [{ "authored-on" => "2026-10" }, 2])
  end

  it "adds the earliest and latest date of each group" do
    get "/Task/$count-by", params: { by: "owner", status: "requested", min: "authored-on", max: "authored-on" }
    expect(response).to have_http_status(:ok), response.body

    groups = JSON.parse(response.body)["parameter"].select { |p| p["name"] == "group" }
    of_a = groups.find { |g| g["part"].any? { |part| part.dig("valueReference", "reference") == "Practitioner/#{owner_a}" } }
    values = of_a["part"].to_h { |part| [part["name"], part["valueDateTime"] || part["valueInteger"]] }
    expect(values["count"]).to eq(3)
    expect(Time.iso8601(values["min"])).to eq(Time.iso8601("2026-10-05T10:00:00+09:00"))
    expect(Time.iso8601(values["max"])).to eq(Time.iso8601("2026-11-02T10:00:00+09:00"))
  end

  it "rejects min on a parameter that is not a date" do
    get "/Task/$count-by", params: { by: "owner", min: "code" }
    expect(response).to have_http_status(:bad_request)
    expect(response.body).to include("min 'code'")
  end

  it "counts a multi-coded resource once per coding" do
    payload = valid_task_payload(for_id: patient_id, owner_id: owner_a)
    payload["code"] = { "coding" => [{ "system" => code_system, "code" => "followup" },
                                     { "system" => code_system, "code" => "urgent" },
                                     { "system" => code_system, "code" => "urgent" }] }
    create_resource("Task", payload)

    groups, total = count_by("Task", by: "code")
    expect(total).to eq(6)
    expect(groups).to include([{ "code" => "followup" }, 4], [{ "code" => "urgent" }, 1])
  end

  it "counts by a boolean" do
    create_resource("Patient", valid_patient_payload("active" => false))
    groups, = count_by("Patient", by: "active")
    expect(groups).to include([{ "active" => false }, 1])
  end

  it "rejects a missing, unsupported or excessive by" do
    get "/Task/$count-by"
    expect(response).to have_http_status(:bad_request)
    get "/Task/$count-by", params: { by: "based-on" }
    expect(response).to have_http_status(:bad_request)
    get "/Task/$count-by", params: { by: "_id" }
    expect(response).to have_http_status(:bad_request)
    get "/Task/$count-by", params: { by: "nope" }
    expect(response).to have_http_status(:bad_request)
    get "/Task/$count-by", params: { by: "owner,code,status" }
    expect(response).to have_http_status(:bad_request)
    get "/Task/$count-by", params: { by: "code", "date-precision" => "week" }
    expect(response).to have_http_status(:bad_request)
  end

  it "rejects unknown search parameters under handling=strict only" do
    get "/Task/$count-by", params: { by: "code", bogus: "1" }, headers: { "Prefer" => "handling=strict" }
    expect(response).to have_http_status(:bad_request)
    get "/Task/$count-by", params: { by: "code", bogus: "1" }
    expect(response).to have_http_status(:ok)
  end
end
