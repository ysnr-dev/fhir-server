# Serves the type-level and instance-level FHIR interactions for every resource
# type registered in Fhir::ResourceRegistry. The concrete type comes from the
# route's `defaults: { resource_type: ... }` (see config/routes.rb), so adding a
# resource requires no new controller.
class FhirResourcesController < ApplicationController
  include FhirAuditing # first, so halted (401/403) requests are audited too

  before_action :authorize_interaction
  before_action :set_record, only: %i[history vread]

  # $validate computes without persisting and reveals nothing stored, so it
  # rides on the read scope alongside the other non-mutating interactions.
  # $next-identifier は登録の一部(番号を消費する)なので write スコープで守る。
  WRITE_ACTIONS = %w[create update conditional_update patch_update destroy conditional_destroy
                     next_identifier].freeze

  # action_name -> restful-interaction code for the audit trail.
  AUDIT_INTERACTIONS = {
    "index" => "search-type",
    "search" => "search-type",
    "show" => "read",
    "vread" => "vread",
    "history" => "history-instance",
    "type_history" => "history-type",
    "create" => "create",
    "update" => "update",
    "conditional_update" => "update",
    "patch_update" => "patch",
    "destroy" => "delete",
    "conditional_destroy" => "delete",
    "everything" => "operation",
    "validate" => "operation",
    "distinct_dates" => "operation",
    "count_by" => "operation",
    "next_identifier" => "operation",
    "lastn" => "operation"
  }.freeze

  # GET /{type} and GET /Patient/:patient_id/{type} (compartment search).
  def index
    run_search(request.query_string)
  end

  # POST /{type}/_search (and the compartment form) -- the same search with the
  # parameters in a form-encoded body, so identifiers and names stay out of
  # the URL and therefore out of access logs and the audit trail's request_path.
  # Parameters on the URL are still honored; the two sets are combined (AND).
  def search
    body = request.raw_post
    if body.present? && request.media_type != "application/x-www-form-urlencoded"
      return render_operation_outcome_single(
        status: :unsupported_media_type,
        severity: "error",
        code: "not-supported",
        diagnostics: "_search requires Content-Type: application/x-www-form-urlencoded"
      )
    end

    run_search([request.query_string, body].reject(&:blank?).join("&"))
  end

  def show
    result = Fhir::Operation.read(resource_type, params[:id], context: access_context)

    # Conditional read: 304 with the current ETag and no body when the client's
    # cached copy is still current.
    if result.success? && not_modified?(result)
      response.set_header("ETag", %(W/"#{result.version_id}"))
      return head :not_modified
    end

    # Per the FHIR spec, reading a Binary with an Accept other than a FHIR
    # JSON type returns the raw decoded content in its native contentType.
    if result.success? && resource_type == "Binary" && !fhir_json_requested?
      return render_binary_content(result)
    end

    render_operation_result(result)
  end

  def create
    payload, parse_error = parse_body
    return render_bad_request(parse_error) if parse_error

    render_operation_result(
      Fhir::Operation.create(
        resource_type, payload, if_none_exist: request.headers["If-None-Exist"], context: access_context
      )
    )
  end

  def update
    payload, parse_error = parse_body
    return render_bad_request(parse_error) if parse_error

    render_operation_result(Fhir::Operation.update(resource_type, params[:id], payload, if_match: if_match_version))
  end

  # PUT /{type}?{criteria} -- conditional update. The raw query string is the
  # selection criteria (parsed strictly by Fhir::ConditionalMatch).
  def conditional_update
    payload, parse_error = parse_body
    return render_bad_request(parse_error) if parse_error

    render_operation_result(
      Fhir::Operation.conditional_update(resource_type, request.query_string, payload, context: access_context)
    )
  end

  # PATCH /{type}/:id -- JSON Patch (RFC 6902) only; FHIRPath patch is not
  # supported, so any other media type is 415.
  def patch_update
    unless request.media_type == "application/json-patch+json"
      return render_operation_outcome_single(
        status: :unsupported_media_type,
        severity: "error",
        code: "not-supported",
        diagnostics: "PATCH requires Content-Type: application/json-patch+json"
      )
    end

    operations, parse_error = parse_patch_body
    return render_bad_request(parse_error) if parse_error

    render_operation_result(Fhir::Operation.patch(resource_type, params[:id], operations, if_match: if_match_version))
  end

  # POST /{type}/$validate -- validation without persistence. Accepts the
  # resource directly or wrapped in a Parameters resource (parameter "resource").
  # An optional `profile` (query string, or a Parameters "profile" entry)
  # checks against that specific profile URL instead of the registry default;
  # the query string wins when both are given.
  def validate
    payload, parse_error = parse_body
    return render_bad_request(parse_error) if parse_error

    profile = params[:profile]

    if payload["resourceType"] == "Parameters"
      parameters = Array(payload["parameter"]).select { |p| p.is_a?(Hash) }
      profile ||= parameters.find { |p| p["name"] == "profile" }&.values_at("valueUri", "valueCanonical", "valueString")&.compact&.first
      payload = parameters.find { |p| p["name"] == "resource" }&.dig("resource")
      return render_bad_request("Parameters must contain a 'resource' parameter") unless payload.is_a?(Hash)
    end

    render_operation_result(Fhir::Operation.validate(resource_type, payload, profile: profile))
  end

  # GET /Patient/:id/$everything -- the patient compartment as one Bundle.
  def everything
    model = Fhir::ResourceRegistry.entry_for(resource_type).fetch(:model)
    record = model.find_by(id: params[:id])
    return render_not_found unless record
    # Another patient's compartment is a 404, not a 403 -- same reasoning as
    # Fhir::Operation#read.
    return render_not_found if access_context && !access_context.allows_patient?(record.id)
    return render_gone if record.deleted?

    since = parse_since_param
    return if since == :invalid # already rendered 400

    bundle = Fhir::PatientEverything.call(patient: record, base_url: base_url, types: everything_types, since: since)
    render_fhir_resource(bundle, status: :ok)
  rescue Fhir::PatientEverything::InvalidType => e
    render_operation_outcome_single(status: :bad_request, severity: "error", code: "value", diagnostics: e.message)
  end

  # GET /{type}/$distinct-dates -- ある date 検索パラメータが取る値の重複なし集合。
  # 検索条件は通常の検索パラメータと同じで、Prefer: handling=strict も同様に効く。
  def distinct_dates
    result = Fhir::DistinctDates.call(
      resource_type, request.query_string, context: access_context, handling: preferred_handling
    )
    render_operation_result(result)
  end

  # GET /{type}/$count-by -- 検索に当たったリソースを検索パラメータの値ごとに数える。
  def count_by
    result = Fhir::CountBy.call(
      resource_type, request.query_string, context: access_context, handling: preferred_handling
    )
    render_operation_result(result)
  end

  # GET /Observation/$lastn -- 項目(code)ごとの最新 N 件(max、既定 1)。検索条件は
  # 通常の検索パラメータと同じ。
  def lastn
    result = Fhir::LastN.call(
      request.query_string, base_url: base_url, context: access_context, handling: preferred_handling
    )
    render_operation_result(result)
  end

  # GET /{type}/$next-identifier?system=... -- その identifier system で次に使える番号。
  def next_identifier
    render_operation_result(Fhir::NextIdentifier.call(resource_type, params[:system]))
  end

  def destroy
    render_operation_result(Fhir::Operation.delete(resource_type, params[:id]))
  end

  # DELETE /{type}?{criteria} -- conditional delete of every match, same
  # criteria handling as conditional update.
  def conditional_destroy
    render_operation_result(
      Fhir::Operation.conditional_delete(resource_type, request.query_string, context: access_context)
    )
  end

  def history
    return render_not_found unless @record

    versions = Fhir::Repository.history(resource_type, @record.id)
    bundle = BundleBuilder.history(resource_id: @record.id, versions: versions, base_url: base_url, resource_type: resource_type)
    render_fhir_resource(bundle, status: :ok)
  end

  # GET /{type}/_history -- history of every resource of this type, newest first.
  #
  # With search parameters (`/ServiceRequest/_history?based-on=ServiceRequest/X`)
  # it narrows to the resources those criteria match, deleted ones included, and
  # returns every version of them. This is how a client rebuilds what a
  # multi-resource record (an order header and its item lines) looked like at
  # each edit: an item deleted since then no longer turns up in a search, but
  # its versions do here. Unlike plain search, an unsupported parameter is a 400
  # -- silently dropping it would widen the result to the whole type.
  #
  # `_deleted=true` (non-standard) keeps only the resources that are deleted
  # NOW, with or without criteria: "which records in this range were deleted"
  # without paging through the versions of everything that still exists.
  def type_history
    history_params = parse_history_params
    return if history_params.nil? # already rendered 400

    resource_ids = nil
    if history_params.criteria? || history_params.deleted_only
      searcher = Fhir::Search.new(
        resource_type, Fhir::SearchParams.parse(history_params.criteria),
        context: access_context, include_deleted: true
      )
      unsupported = searcher.unsupported_clause_names
      if unsupported.any?
        return render_outcome(
          Fhir::OperationOutcome.error("not-supported", "Unsupported search parameter(s) for history: #{unsupported.join(', ')}"),
          status: :bad_request
        )
      end

      rejection = Fhir::Operation.search_rejection(searcher)
      return render_operation_result(rejection) if rejection

      scope = searcher.filtered_scope
      scope = scope.where(deleted: true) if history_params.deleted_only
      resource_ids = scope.select(:id)
    end

    page = Fhir::Repository.type_history(
      resource_type, since: history_params.since, count: history_params.count, offset: history_params.offset,
                     resource_ids: resource_ids
    )
    render_fhir_resource(
      BundleBuilder.history_page(page: page, base_url: base_url, path: "#{resource_type}/_history", params: history_params),
      status: :ok
    )
  end

  def vread
    return render_not_found unless @record

    version = Fhir::Repository.version(resource_type, @record.id, params[:vid].to_i)
    return render_not_found unless version
    return render_gone if version.deleted

    render_fhir_resource(
      Fhir::Meta.apply(version.content, version_id: version.version_id, last_updated: version.last_updated),
      status: :ok,
      version_id: version.version_id
    )
  end

  private

  def resource_type
    params[:resource_type]
  end

  def run_search(query_string)
    patient_id = compartment_patient_id
    return if patient_id && !compartment_searchable?(patient_id) # already rendered

    result = Fhir::Operation.search(
      resource_type, query_string,
      base_url: base_url, context: access_context, handling: preferred_handling,
      compartment_patient_id: patient_id
    )
    render_operation_result(result)
  end

  # Read from the path only: on a form-encoded POST the body is merged into
  # `params`, and a `patient_id=` field there must not open a compartment.
  def compartment_patient_id
    request.path_parameters[:patient_id]
  end

  # Renders the error and returns false unless Patient/{patient_id}/{type} can
  # be searched. The patient checks mirror $everything: another patient's
  # compartment is a 404 (no existence disclosure), a deleted patient a 410.
  def compartment_searchable?(patient_id)
    if Fhir::PatientCompartment.reference_columns_for(resource_type).empty?
      render_outcome(
        Fhir::OperationOutcome.error("not-supported", "#{resource_type} is not in the Patient compartment"),
        status: :bad_request
      )
      return false
    end

    patient = Patient.find_by(id: patient_id)
    reference = "Patient/#{patient_id}"
    if patient.nil? || (access_context && !access_context.allows_patient?(patient.id))
      render_outcome(Fhir::OperationOutcome.not_found(reference), status: :not_found)
      return false
    end
    if patient.deleted?
      render_outcome(Fhir::OperationOutcome.gone(reference), status: :gone)
      return false
    end

    true
  end

  def authorize_interaction
    return unless Fhir::Auth.enabled?

    access = WRITE_ACTIONS.include?(action_name) ? :write : :read
    # Unfiltered type-level history returns every version of every record of
    # the type, across all patients -- so it is system-scope only. Narrowed by
    # search parameters it goes through Fhir::Search like a search does
    # (compartment included), so the ordinary read scope covers it.
    authorize_fhir_request!([[resource_type, access]], require_system: unfiltered_type_history?)
  end

  def unfiltered_type_history?
    action_name == "type_history" && Fhir::HistoryParams.parse(request.query_string).criteria.blank?
  rescue Fhir::HistoryParams::InvalidSince
    true
  end

  def audit_interaction
    AUDIT_INTERACTIONS[action_name]
  end

  def audit_resource_type
    resource_type
  end

  # The created resource's id only exists after the fact -- recover it from
  # the Location header ({base}/{type}/{id}/_history/{vid}).
  def audit_resource_id
    return params[:id] if params[:id].present?

    response.get_header("Location")&.match(%r{/#{resource_type}/([^/]+)/_history/})&.captures&.first
  end

  # Loaded by id, so the compartment check happens after the fact. Treating an
  # out-of-compartment hit as a miss lets the existing `unless @record` guards
  # render the same 404 a nonexistent id would -- no existence disclosure.
  def set_record
    model = Fhir::ResourceRegistry.entry_for(resource_type).fetch(:model)
    record = model.find_by(id: params[:id])
    @record = record if record && (access_context.nil? || access_context.allows_record?(resource_type, record))
  end

  # The raw ETag is passed through: Fhir::ETag unwraps it where the version is
  # compared, so this and Bundle.entry.request.ifMatch behave identically.
  def if_match_version
    request.headers["If-Match"].presence
  end

  # `Prefer: handling=strict` asks that parameters the server would silently
  # drop fail the search instead (400 + OperationOutcome). The header is a
  # comma-separated list of preferences (e.g. "return=minimal, handling=strict");
  # anything other than handling=strict -- including the spec's explicit
  # handling=lenient -- selects the default lenient behavior.
  def preferred_handling
    prefer_tokens.include?("handling=strict") ? "strict" : nil
  end

  # Absent or wildcard Accept defaults to the FHIR JSON representation.
  def fhir_json_requested?
    accept = request.headers["Accept"].to_s
    accept.blank? || accept.include?("json") || accept.include?("*/*")
  end

  def render_binary_content(result)
    response.set_header("ETag", %(W/"#{result.version_id}"))
    # Binary.data validity is enforced at write time (BinaryValidator).
    send_data Base64.strict_decode64(result.resource["data"].to_s),
              type: result.resource["contentType"] || "application/octet-stream",
              disposition: "inline"
  end

  # If-None-Match takes precedence over If-Modified-Since (RFC 9110 section 13.1.3).
  def not_modified?(result)
    if_none_match = request.headers["If-None-Match"]
    if if_none_match.present?
      etag = if_none_match.gsub(%r{^W/}, "").delete('"').strip
      return etag == "*" || etag == result.version_id.to_s
    end

    threshold = parse_http_date(request.headers["If-Modified-Since"])
    return false unless threshold

    # HTTP dates carry second precision, so truncate before comparing --
    # otherwise sub-second lastUpdated fractions would always read as newer.
    Time.iso8601(result.resource.dig("meta", "lastUpdated")).change(usec: 0) <= threshold
  end

  def parse_http_date(header)
    return nil if header.blank?

    Time.httpdate(header)
  rescue ArgumentError
    nil
  end

  def type_filter_param
    raw = params[:_type]
    raw.present? ? raw.split(",").map(&:strip).reject(&:blank?) : nil
  end

  # $everything sweeps the whole compartment, so it can reach types the caller
  # never named and the up-front scope check never saw. Narrow it to the types
  # the token may read, whatever kind of token it is; an unnamed _type then means "everything I may read"
  # rather than "everything". An explicitly requested but unconsented type is
  # dropped silently, matching how search treats clauses it will not honour.
  def type_filter_for_context
    Fhir::ResourceRegistry.types.select { |type| access_context.readable_type?(type) }
  end

  def everything_types
    return type_filter_param unless access_context

    requested = type_filter_param
    return type_filter_for_context unless requested

    # Reject genuinely unknown types (400) before the consent filter would
    # silently swallow them along with the merely-unconsented ones.
    unknown = requested - Fhir::ResourceRegistry.types
    raise Fhir::PatientEverything::InvalidType, "Unsupported _type value(s): #{unknown.join(', ')}" if unknown.any?

    requested & type_filter_for_context
  end

  # Returns a Time, nil (absent), or :invalid after rendering the 400.
  def parse_since_param
    Fhir::QueryParam.parse_instant(params[:_since], name: "_since")
  rescue Fhir::QueryParam::InvalidInstant => e
    render_outcome(Fhir::OperationOutcome.error("value", e.message), status: :bad_request)
    :invalid
  end

  def render_not_found
    render_outcome(Fhir::OperationOutcome.not_found("#{resource_type}/#{params[:id]}"), status: :not_found)
  end

  def render_gone
    render_outcome(Fhir::OperationOutcome.gone("#{resource_type}/#{params[:id]}"), status: :gone)
  end
end
