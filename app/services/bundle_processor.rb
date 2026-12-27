class BundleProcessor
  VALID_TYPES = %w[transaction batch].freeze
  # Transactions apply mutations in a fixed order regardless of entry order,
  # so references created earlier in the request are resolvable later.
  PROCESSING_ORDER = %w[DELETE POST PUT PATCH GET].freeze

  PATCH_CONTENT_TYPE = "application/json-patch+json".freeze

  # A conditional reference: "Type?criteria" (vs the literal "Type/id").
  CONDITIONAL_REFERENCE_PATTERN = %r{\A([A-Za-z]+)\?(.+)\z}.freeze

  # Element keys whose value can point at another entry of the same bundle:
  # Reference.reference and Attachment.url (e.g. an image referenced by the
  # questionnaire-itemMedia extension).
  REFERENCING_KEYS = %w[reference url].freeze

  # Raised while resolving a conditional reference that doesn't select exactly
  # one resource; caught per-entry and converted to a failing entry result.
  class UnresolvableConditionalReference < StandardError
    attr_reader :status, :code

    def initialize(status, code, message)
      @status = status
      @code = code
      super(message)
    end
  end

  # The entry urls served, by method. Anything longer or `_` / `$`-prefixed is
  # another interaction (Patient/1/_history, Patient/1/$everything,
  # Patient/$validate, Patient/1/Observation) that has its own endpoint.
  # Answering it as if the rest of the path were not there would read, create or
  # delete the wrong thing.
  SERVED_URLS = {
    "POST" => "{type}",
    "GET" => "{type}/{id} or {type}?{params}"
  }.tap { |forms| forms.default = "{type}/{id} or {type}?{criteria}" }.freeze

  Response = Struct.new(:status, :body, keyword_init: true)

  def self.call(bundle, base_url:, context: nil)
    new(bundle, base_url, context: context).call
  end

  # context: a Fhir::PatientContext or Fhir::ScopeContext bounding what the
  # entries may read beyond the type each names (which BundlesController has
  # already checked): GET results, conditional criteria, conditional references.
  def initialize(bundle, base_url, context: nil)
    @bundle = bundle
    @base_url = base_url
    @context = context
  end

  def call
    return type_error unless VALID_TYPES.include?(bundle["type"])
    return entries_error unless bundle["entry"].is_a?(Array) && bundle["entry"].any?

    bundle["type"] == "batch" ? process_batch : process_transaction
  end

  private

  attr_reader :bundle, :base_url, :context

  def type_error
    Response.new(
      status: :unprocessable_content,
      body: Fhir::OperationOutcome.single(
        severity: "error",
        code: "value",
        diagnostics: "Bundle.type must be 'transaction' or 'batch', got #{bundle['type'].inspect}"
      )
    )
  end

  def entries_error
    Response.new(
      status: :unprocessable_content,
      body: Fhir::OperationOutcome.single(
        severity: "error",
        code: "required",
        diagnostics: "Bundle.entry is required and must be a non-empty array"
      )
    )
  end

  # Each entry is processed independently; failures don't affect other entries.
  def process_batch
    entries = bundle["entry"]
    response_entries = entries.map { |entry| build_response_entry(entry, dispatch_batch_entry(entry)) }

    Response.new(
      status: :ok,
      body: { "resourceType" => "Bundle", "type" => "batch-response", "entry" => response_entries }
    )
  end

  # An entry that blows up gets the 500 it would have had on its own. The
  # entries before it are already committed, so losing the whole response would
  # leave the client not knowing what was stored.
  def dispatch_batch_entry(entry)
    return malformed_entry_error unless well_formed_entry?(entry)

    dispatch_entry(entry)
  rescue StandardError => e
    Rails.logger.error("Batch entry failed: #{e.class}: #{e.message}\n#{e.backtrace&.first(10)&.join("\n")}")
    entry_error(
      :internal_server_error, "exception",
      Rails.env.production? ? "An internal error occurred" : e.message.scrub
    )
  end

  def well_formed_entry?(entry)
    entry.is_a?(Hash) && entry["request"].is_a?(Hash)
  end

  def malformed_entry_error
    entry_error(:bad_request, "structure", "Bundle.entry must be an object with a request")
  end

  # All-or-nothing: pre-assign ids for POST entries so same-bundle urn:uuid
  # references resolve, apply in FHIR processing order inside one DB
  # transaction, and roll back entirely if any entry fails.
  def process_transaction
    entries = bundle["entry"]
    malformed = entries.index { |entry| !well_formed_entry?(entry) }
    return failed_transaction_response(malformed, malformed_entry_error) if malformed

    # "Type/id" => index of the entry that writes it.
    written = {}
    entries.each_with_index do |entry, i|
      next unless (reference = literal_target(entry))
      return failed_transaction_response(i, repeated_target_error(reference, written[reference])) if written.key?(reference)

      written[reference] = i
    end

    results = Array.new(entries.size)
    failure_index = nil

    ActiveRecord::Base.transaction do
      # Before assign_ids, which decides from the criteria whether an entry's
      # fullUrl stands for an existing resource or a new one.
      Fhir::ConditionalMatch.lock!(conditional_criteria(entries))
      pre_assigned_ids = assign_ids(entries)
      reference_map = build_reference_map(entries, pre_assigned_ids)
      resolved_resources = entries.map { |entry| entry["resource"] ? resolve_references(entry["resource"], reference_map) : entry["resource"] }

      execution_order(entries, resolved_resources, pre_assigned_ids).each do |i|
        result = dispatch_transaction_entry(entries[i], resolved_resources[i], pre_assigned_ids[i])
        result = claim_targets(result, i, written) if result.success?
        results[i] = result

        next if result.success?

        failure_index = i
        raise ActiveRecord::Rollback
      end
    end

    return failed_transaction_response(failure_index, results[failure_index]) if failure_index

    response_entries = entries.each_index.map { |i| build_response_entry(entries[i], results[i]) }
    Response.new(
      status: :ok,
      body: { "resourceType" => "Bundle", "type" => "transaction-response", "entry" => response_entries }
    )
  end

  # Two entries of a transaction may not write the same resource (R4: "If any
  # resource identities (including resolved identities from conditional
  # update/delete) overlap in steps 1-3, then the transaction SHALL fail").
  # Entries are applied by method and not in the order they are listed, so the
  # client could not tell which of the two would win.
  #
  # The "Type/id" an entry's url says it writes, or nil when that is only known
  # once it has been applied (#claim_targets) or it writes nothing.
  def literal_target(entry)
    method = method_of(entry)
    url = entry.dig("request", "url")
    resource_type, id = parse_url(url)
    return nil unless %w[PUT PATCH DELETE].include?(method) && id.present? && served_url?(method, url)

    "#{resource_type}/#{id}"
  end

  # Adds the resources a create or a conditional update/delete turned out to
  # write to `written`. Returns the entry's result, or the failure when another
  # entry writes one of them too.
  #
  # A conditional create that found a resource wrote nothing, so that resource
  # may be written elsewhere -- unless this transaction created it: references
  # to this entry's fullUrl have by then been given another id.
  def claim_targets(result, index, written)
    entries = bundle["entry"]
    entry = entries[index]
    method = method_of(entry)
    return result if method == "GET" || literal_target(entry)

    found_only = method == "POST" && result.status == :ok
    Array(result.resource_ids || result.resource_id).each do |id|
      reference = "#{extract_resource_type(entry.dig('request', 'url'))}/#{id}"
      other = written[reference]
      if other && (!found_only || method_of(entries[other]) == "POST")
        return repeated_target_error(reference, other)
      end

      written[reference] = index unless found_only
    end
    result
  end

  def repeated_target_error(reference, other_index)
    entry_error(
      :bad_request, "invalid",
      "#{reference} is also written by Bundle.entry[#{other_index}]; a transaction may write each resource only once"
    )
  end

  # [resource_type, criteria] of the entries that may create a resource when
  # nothing matches.
  def conditional_criteria(entries)
    entries.filter_map do |entry|
      resource_type, id, query_string = parse_url(entry.dig("request", "url"))
      criteria =
        case method_of(entry)
        when "POST" then entry.dig("request", "ifNoneExist")
        when "PUT" then query_string if id.blank?
        end
      [resource_type, criteria] if criteria.present?
    end
  end

  def failed_transaction_response(index, result)
    outcome = (result.outcome || Fhir::OperationOutcome.single(
      severity: "error", code: "processing", diagnostics: "Bundle.entry[#{index}] failed"
    )).deep_dup
    Array(outcome["issue"]).each { |issue| issue["expression"] = ["Bundle.entry[#{index}]"] + Array(issue["expression"]) }

    Response.new(status: result.status, body: outcome)
  end

  # Transaction-only wrapper around dispatch_entry: resolves "Type?criteria"
  # conditional references in the entry's resource first. Running inside the
  # DB transaction at dispatch time (not upfront) means references to
  # resources created by earlier entries of the same transaction resolve too.
  def dispatch_transaction_entry(entry, resource, id_override)
    resource = resolve_conditional_references(resource) if resource

    dispatch_entry(entry, resource: resource, id_override: id_override)
  rescue UnresolvableConditionalReference => e
    entry_error(e.status, e.code, e.message)
  end

  def dispatch_entry(entry, resource: entry["resource"], id_override: nil)
    req = entry["request"] || {}
    method = req["method"].to_s.upcase
    resource_type, id, query_string = parse_url(req["url"])

    return entry_error(:bad_request, "structure", "Bundle.entry.request.url is missing or invalid") if resource_type.blank?
    return entry_error(:bad_request, "not-supported", "Unsupported resourceType '#{resource_type}'") unless Fhir::ResourceRegistry.supported?(resource_type)
    return unserved_url_error(method, req["url"]) unless served_url?(method, req["url"])

    case method
    when "POST"
      Fhir::Operation.create(
        resource_type, resource, id: id_override, if_none_exist: req["ifNoneExist"], context: context
      )
    when "GET"
      if id.present?
        Fhir::Operation.read(resource_type, id, context: context)
      else
        Fhir::Operation.search(resource_type, query_string.to_s, base_url: base_url, context: context)
      end
    when "PUT"
      if id.present?
        Fhir::Operation.update(resource_type, id, resource, if_match: req["ifMatch"])
      elsif query_string.present?
        Fhir::Operation.conditional_update(resource_type, query_string, resource, context: context)
      else
        entry_error(:bad_request, "structure", "PUT requires an id or search criteria in Bundle.entry.request.url")
      end
    when "DELETE"
      if id.present?
        Fhir::Operation.delete(resource_type, id)
      elsif query_string.present?
        Fhir::Operation.conditional_delete(resource_type, query_string, context: context)
      else
        entry_error(:bad_request, "structure", "DELETE requires an id or search criteria in Bundle.entry.request.url")
      end
    when "PATCH"
      return entry_error(:bad_request, "structure", "PATCH requires an id in Bundle.entry.request.url") if id.blank?

      operations, patch_error = decode_patch_document(resource)
      return entry_error(:bad_request, "structure", patch_error) if patch_error

      Fhir::Operation.patch(resource_type, id, operations, if_match: req["ifMatch"])
    else
      entry_error(:bad_request, "not-supported", "Unsupported Bundle.entry.request.method '#{method}'")
    end
  end

  def served_url?(method, url)
    _type, id, *rest = path_segments(url)
    return false if rest.any?

    id.blank? || (method != "POST" && !id.start_with?("_", "$"))
  end

  def unserved_url_error(method, url)
    entry_error(
      :bad_request, "not-supported",
      "Bundle.entry.request.url '#{url}' is not supported for #{method} in a Bundle; use #{SERVED_URLS[method]}, " \
      "or send the request on its own"
    )
  end

  # Per the FHIR spec, a Bundle PATCH entry carries its patch document as a
  # Binary resource: contentType application/json-patch+json, data base64.
  # Returns [operations, nil] or [nil, error_message].
  def decode_patch_document(resource)
    unless resource.is_a?(Hash) && resource["resourceType"] == "Binary"
      return [nil, "PATCH entry requires a Binary resource carrying the patch document"]
    end
    unless resource["contentType"] == PATCH_CONTENT_TYPE
      return [nil, "Binary.contentType must be '#{PATCH_CONTENT_TYPE}', got #{resource['contentType'].inspect}"]
    end

    operations = JSON.parse(Base64.strict_decode64(resource["data"].to_s))
    return [nil, "The decoded patch document must be a JSON array of operations"] unless operations.is_a?(Array)

    [operations, nil]
  rescue ArgumentError
    [nil, "Binary.data must be valid base64"]
  rescue JSON::ParserError => e
    [nil, "Binary.data does not decode to valid JSON: #{e.message}"]
  end

  def entry_error(status, code, diagnostics)
    Fhir::Operation::Result.failure(status, Fhir::OperationOutcome.error(code, diagnostics))
  end

  def build_response_entry(entry, result)
    status_code = Rack::Utils::SYMBOL_TO_STATUS_CODE[result.status] || 500
    reason = Rack::Utils::HTTP_STATUS_CODES[status_code]

    response = { "status" => "#{status_code} #{reason}" }
    response["location"] = "#{base_url}/#{result.location_path}" if result.location_path
    response["etag"] = %(W/"#{result.version_id}") if result.version_id
    response["outcome"] = result.outcome if result.outcome

    entry_hash = { "response" => response }
    entry_hash["resource"] = result.resource if result.resource && result.outcome.nil?
    entry_hash
  end

  # Only POST entries need a pre-assigned id: their server-generated id is
  # otherwise unknown until creation, which is too late for other entries
  # in the same transaction to reference it via fullUrl.
  def assign_ids(entries)
    entries.map do |entry|
      next nil unless method_of(entry) == "POST"

      resource_type = extract_resource_type(entry.dig("request", "url"))
      next nil unless Fhir::ResourceRegistry.supported?(resource_type)

      if_none_exist_match(entry, resource_type)&.id || SecureRandom.uuid
    end
  end

  # When a POST entry carries ifNoneExist and exactly one resource already
  # matches, the entry returns that existing resource instead of creating one --
  # so same-bundle urn:uuid references to the entry's fullUrl must resolve to
  # the EXISTING id, not a fresh one. Invalid or ambiguous criteria are left
  # for dispatch to reject (inside the transaction, so nothing is committed).
  def if_none_exist_match(entry, resource_type)
    criteria = entry.dig("request", "ifNoneExist")
    return nil if criteria.blank?

    match = Fhir::ConditionalMatch.call(resource_type, criteria, context: context)
    match.outcome == :one ? match.record : nil
  end

  def build_reference_map(entries, pre_assigned_ids)
    map = {}
    entries.each_with_index do |entry, i|
      next unless pre_assigned_ids[i]

      full_url = entry["fullUrl"]
      next if full_url.blank?

      resource_type = extract_resource_type(entry.dig("request", "url"))
      map[full_url] = "#{resource_type}/#{pre_assigned_ids[i]}"
    end
    map
  end

  # Rewrites same-bundle fullUrl placeholders to literal "Type/id".
  #
  # Both Reference.reference and Attachment.url can point at another entry:
  # Attachment.url is how an image entry is referenced by e.g. the
  # questionnaire-itemMedia extension. Only values present in reference_map
  # (the bundle's own fullUrls) are touched, so ordinary absolute URLs --
  # including extension urls, which share the "url" key -- are left alone.
  def resolve_references(node, reference_map)
    case node
    when Hash
      node.each_with_object({}) do |(k, v), acc|
        acc[k] = if REFERENCING_KEYS.include?(k) && v.is_a?(String) && reference_map.key?(v)
                   reference_map[v]
                 else
                   resolve_references(v, reference_map)
                 end
      end
    when Array
      node.map { |item| resolve_references(item, reference_map) }
    else
      node
    end
  end

  # Rewrites conditional references ("Type?criteria") to literal ones
  # ("Type/id"). A reference that doesn't select exactly one resource raises
  # UnresolvableConditionalReference, failing the entry (and the transaction).
  def resolve_conditional_references(node)
    case node
    when Hash
      node.each_with_object({}) do |(k, v), acc|
        acc[k] = if k == "reference" && v.is_a?(String) && (match = v.match(CONDITIONAL_REFERENCE_PATTERN)) &&
                    Fhir::ResourceRegistry.supported?(match[1])
                   resolve_conditional_reference(match[1], match[2], v)
                 else
                   resolve_conditional_references(v)
                 end
      end
    when Array
      node.map { |item| resolve_conditional_references(item) }
    else
      node
    end
  end

  # Looking the target up is a search of its type, which the entry's own scope
  # check does not cover.
  def resolve_conditional_reference(resource_type, criteria, original)
    if context && !context.readable_type?(resource_type)
      raise UnresolvableConditionalReference.new(
        :forbidden, "forbidden",
        "Conditional reference '#{original}' reads #{resource_type}, which the granted scopes do not cover"
      )
    end

    match = Fhir::ConditionalMatch.call(resource_type, criteria, context: context)
    case match.outcome
    when :one
      "#{resource_type}/#{match.record.id}"
    when :none
      raise UnresolvableConditionalReference.new(
        :precondition_failed, "not-found", "Conditional reference '#{original}' matched no resources"
      )
    when :multiple
      raise UnresolvableConditionalReference.new(
        :precondition_failed, "multiple-matches", "Conditional reference '#{original}': #{match.diagnostics}"
      )
    when :forbidden
      raise UnresolvableConditionalReference.new(
        :forbidden, "forbidden", "Conditional reference '#{original}': #{match.diagnostics}"
      )
    else
      raise UnresolvableConditionalReference.new(
        :bad_request, "invalid", "Conditional reference '#{original}': #{match.diagnostics}"
      )
    end
  end

  # Orders entries by FHIR processing tier (DELETE, POST, PUT, PATCH, GET).
  # Within the POST tier specifically, entries are further topologically
  # sorted by same-bundle urn:uuid dependency: if entry A's resource
  # references entry B's pre-assigned id, B must run before A, regardless
  # of their relative position in the request's entry array. Other tiers
  # don't need this because the tier ordering itself already guarantees
  # anything a PUT/PATCH/GET could reference from this bundle (a POST) has
  # already run.
  def execution_order(entries, resolved_resources, pre_assigned_ids)
    tiers = Hash.new { |h, k| h[k] = [] }
    entries.each_index { |i| tiers[PROCESSING_ORDER.index(method_of(entries[i])) || PROCESSING_ORDER.size] << i }

    post_tier = PROCESSING_ORDER.index("POST")

    (0..PROCESSING_ORDER.size).flat_map do |tier|
      indices = tiers[tier]
      tier == post_tier ? topological_sort(indices, entries, resolved_resources, pre_assigned_ids) : indices
    end
  end

  def topological_sort(indices, entries, resolved_resources, pre_assigned_ids)
    created_reference = indices.index_with do |i|
      "#{extract_resource_type(entries[i].dig('request', 'url'))}/#{pre_assigned_ids[i]}"
    end

    remaining = indices.dup
    sorted = []

    until remaining.empty?
      ready, blocked = remaining.partition do |i|
        (remaining - [i]).none? { |j| references?(resolved_resources[i], created_reference[j]) }
      end

      # A dependency cycle would leave `ready` empty; fall back to remaining
      # array order rather than looping forever.
      if ready.empty?
        sorted.concat(remaining)
        break
      end

      sorted.concat(ready)
      remaining = blocked
    end

    sorted
  end

  def references?(resource, literal)
    case resource
    when Hash
      resource.any? { |k, v| (REFERENCING_KEYS.include?(k) && v == literal) || references?(v, literal) }
    when Array
      resource.any? { |item| references?(item, literal) }
    else
      false
    end
  end

  def method_of(entry)
    entry.dig("request", "method").to_s.upcase
  end

  def extract_resource_type(url)
    path_segments(url).first
  end

  def path_segments(url)
    url.to_s.split("?", 2).first.to_s.split("/")
  end

  def parse_url(url)
    [*path_segments(url).first(2), nil, nil].first(2) + [url.to_s.split("?", 2)[1]]
  end
end
