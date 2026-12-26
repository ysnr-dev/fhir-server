require "rails_helper"

# Two requests really running at once, each on its own connection -- which is why
# the transactional fixtures are off and the rows are removed by hand.
#
# The read half of each operation is slowed down, so that without a lock both
# requests are certain to have read before either writes.
RSpec.describe "Concurrent writes" do
  self.use_transactional_tests = false

  let(:system) { "urn:test:concurrent-writes:#{SecureRandom.hex(6)}" }

  after do
    ids = Patient.where("content @> ?", { identifier: [{ system: system }] }.to_json).pluck(:id)
    [ResourceVersion, ResourceIdentifier, ResourceToken].each { |model| model.where(resource_id: ids).delete_all }
    Patient.where(id: ids).delete_all
  end

  def payload(overrides = {})
    { "resourceType" => "Patient", "identifier" => [{ "system" => system, "value" => "1" }],
      "name" => [{ "family" => "山田" }], "gender" => "male", "birthDate" => "1990-01-01" }.merge(overrides)
  end

  def slow_down(receiver, method)
    allow(receiver).to receive(method).and_wrap_original do |original, *args, **options|
      original.call(*args, **options).tap { sleep 0.3 }
    end
  end

  def at_once(*jobs)
    jobs.map { |job| Thread.new { ActiveRecord::Base.connection_pool.with_connection { job.call } } }.map(&:value)
  end

  def patients
    Patient.where("content @> ?", { identifier: [{ system: system }] }.to_json)
  end

  it "creates one resource for two identical conditional creates" do
    slow_down(Fhir::ConditionalMatch, :call)
    create = -> { Fhir::Operation.create("Patient", payload, if_none_exist: "identifier=#{system}|1") }

    results = at_once(create, create)

    expect(results.map(&:status)).to contain_exactly(:created, :ok)
    expect(results.map(&:resource_id).uniq.size).to eq(1)
    expect(patients.count).to eq(1)
  end

  it "creates one resource for two identical conditional updates" do
    slow_down(Fhir::ConditionalMatch, :call)
    upsert = -> { Fhir::Operation.conditional_update("Patient", "identifier=#{system}|1", payload) }

    expect(at_once(upsert, upsert).map(&:status)).to contain_exactly(:created, :ok)
    expect(patients.count).to eq(1)
  end

  it "points the references of the losing transaction at the resource the other one created" do
    slow_down(Fhir::ConditionalMatch, :call)
    urn = "urn:uuid:#{SecureRandom.uuid}"
    link = lambda do |value|
      { "resource" => payload("identifier" => [{ "system" => system, "value" => value }],
                              "link" => [{ "other" => { "reference" => urn }, "type" => "seealso" }]),
        "request" => { "method" => "POST", "url" => "Patient" } }
    end
    transaction = lambda do |value|
      BundleProcessor.call(
        { "resourceType" => "Bundle", "type" => "transaction", "entry" => [
          { "fullUrl" => urn, "resource" => payload,
            "request" => { "method" => "POST", "url" => "Patient", "ifNoneExist" => "identifier=#{system}|1" } },
          link.call(value)
        ] }, base_url: "http://test"
      )
    end

    results = at_once(-> { transaction.call("a") }, -> { transaction.call("b") })

    expect(results.map(&:status)).to eq(%i[ok ok])
    shared, linked = patients.partition { |p| p.content.dig("identifier", 0, "value") == "1" }
    expect(shared.size).to eq(1)
    expect(linked.map { |p| p.content.dig("link", 0, "other", "reference") }).to eq(["Patient/#{shared.first.id}"] * 2)
  end

  it "keeps both of two patches to the same resource" do
    slow_down(Fhir::JsonPatch, :apply)
    id = Fhir::Operation.create("Patient", payload).resource_id
    patch = lambda do |path, value|
      -> { Fhir::Operation.patch("Patient", id, [{ "op" => "add", "path" => path, "value" => value }]) }
    end

    results = at_once(patch.call("/telecom", [{ "system" => "phone", "value" => "03-0000-0000" }]),
                      patch.call("/maritalStatus", { "text" => "既婚" }))

    expect(results.map(&:status)).to eq(%i[ok ok])
    expect(Patient.find(id).content).to include("telecom", "maritalStatus")
    expect(Patient.find(id).version_id).to eq(3)
  end
end
