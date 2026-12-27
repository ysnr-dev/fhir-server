module Fhir
  # Executes a single FHIR interaction (create/read/update/delete/search) against
  # whichever resource type is registered in Fhir::ResourceRegistry, independent
  # of HTTP. Used by both the per-resource controllers and Bundle transaction/batch
  # processing so the two share identical validation/persistence behavior.
  class Operation
    # resource_id: the one resource the interaction was about; resource_ids: every
    # resource a conditional delete removed.
    Result = Struct.new(
      :status, :resource, :location_path, :version_id, :outcome, :resource_id, :resource_ids, keyword_init: true
    ) do
      def success?
        # Rack::Utils.status_code (not the SYMBOL_TO_STATUS_CODE hash) so renamed
        # symbols (e.g. Rack 3's :unprocessable_entity -> :unprocessable_content)
        # resolve through Rack's deprecation shim instead of silently mapping to 0.
        Rack::Utils.status_code(status) < 400
      end

      def self.failure(status, outcome)
        new(status: status, outcome: outcome)
      end
    end

    def self.create(resource_type, payload, id: nil, if_none_exist: nil, context: nil)
      new(resource_type, context: context).create(payload, id: id, if_none_exist: if_none_exist)
    end

    def self.read(resource_type, id, context: nil)
      new(resource_type, context: context).read(id)
    end

    def self.update(resource_type, id, payload, if_match: nil)
      new(resource_type).update(id, payload, if_match: if_match)
    end

    def self.conditional_update(resource_type, criteria, payload, context: nil)
      new(resource_type, context: context).conditional_update(criteria, payload)
    end

    def self.delete(resource_type, id)
      new(resource_type).delete(id)
    end

    def self.conditional_delete(resource_type, criteria, context: nil)
      new(resource_type, context: context).conditional_delete(criteria)
    end

    def self.patch(resource_type, id, operations, if_match: nil)
      new(resource_type).patch(id, operations, if_match: if_match)
    end

    def self.validate(resource_type, payload, profile: nil)
      new(resource_type).validate(payload, profile: profile)
    end

    def self.search(resource_type, query_string, base_url:, context: nil, handling: nil, compartment_patient_id: nil)
      new(resource_type, context: context).search(
        query_string, base_url: base_url, handling: handling, compartment_patient_id: compartment_patient_id
      )
    end

    # The failing Result for a search whose clauses must not be skipped
    # (Fhir::Search#rejections), or nil. Shared by every endpoint that takes
    # search parameters.
    def self.search_rejection(searcher)
      rejections = searcher.rejections
      return nil if rejections.empty?

      issues = rejections.map { |r| { severity: "error", code: r.code, diagnostics: r.diagnostics } }
      Result.failure(rejections.first.status, Fhir::OperationOutcome.build(issues))
    end

    # context: a Fhir::PatientContext or Fhir::ScopeContext bounding what may be
    # read, or nil for unrestricted access. Writes consult it only for the
    # criteria of conditional interactions, whose chains can read other types.
    def initialize(resource_type, context: nil)
      @resource_type = resource_type
      @entry = ResourceRegistry.entry_for(resource_type)
      @context = context
    end

    def create(payload, id: nil, if_none_exist: nil)
      return unsupported_type_result unless entry
      return resource_type_mismatch_result(payload) unless resource_type_matches?(payload)
      return create_new(payload, id: id) if if_none_exist.blank?

      ConditionalMatch.serialize(resource_type, if_none_exist) do
        match = ConditionalMatch.call(resource_type, if_none_exist, context: context)
        case match.outcome
        when :none then create_new(payload, id: id)
        when :one
          # Conditional create is then a no-op that returns the existing
          # resource (200 OK, not 201).
          record = match.record
          Result.new(status: :ok, resource: resource_for(record), version_id: record.version_id, resource_id: record.id)
        else conditional_failure_result(match)
        end
      end
    rescue ActiveRecord::RecordNotUnique
      # Validator-level uniqueness checks (e.g. Questionnaire canonical) race with
      # concurrent writes; the DB constraint is the last line of defense.
      record_not_unique_result
    end

    def read(id)
      return unsupported_type_result unless entry

      record = entry[:model].find_by(id: id)
      return not_found_result(id) unless record
      # Outside the caller's compartment reads as "not found", ahead of the
      # deleted check: 410 would confirm the resource exists, and 403 would
      # confirm it too. Existence is itself patient information.
      return not_found_result(id) if context && !context.allows_record?(resource_type, record)
      return gone_result(id) if record.deleted?

      Result.new(status: :ok, resource: resource_for(record), version_id: record.version_id, resource_id: record.id)
    end

    def update(id, payload, if_match: nil)
      return unsupported_type_result unless entry

      record = entry[:model].find_by(id: id)
      return not_found_result(id) unless record
      return resource_type_mismatch_result(payload) unless resource_type_matches?(payload)

      malformed = malformed_result(payload)
      return malformed if malformed

      # The payload of a PUT may omit "id"; validators that compare against other
      # records (e.g. Questionnaire canonical uniqueness) need the target id to
      # exclude the resource itself, and the repository stores this id anyway.
      validation = entry[:validator].call(payload.merge("id" => record.id))
      blocked = blocking_validation_result(validation, payload)
      return blocked if blocked

      begin
        updated = repository.update(record, payload, if_match_version: if_match)
      rescue ActiveRecord::RecordNotUnique
        return record_not_unique_result
      rescue StandardError => e
        raise unless e.respond_to?(:current_version_id)

        return Result.failure(
          :precondition_failed,
          Fhir::OperationOutcome.error("conflict", "If-Match versionId does not match current versionId #{e.current_version_id}")
        )
      end

      Result.new(status: :ok, resource: resource_for(updated), version_id: updated.version_id, resource_id: updated.id)
    end

    # PUT /{type}?{criteria}: updates the single resource matching the criteria
    # (200), creates a new one when nothing matches (201, server-assigned id),
    # and fails with 412 when the criteria are ambiguous.
    def conditional_update(criteria, payload)
      return unsupported_type_result unless entry
      return resource_type_mismatch_result(payload) unless resource_type_matches?(payload)

      ConditionalMatch.serialize(resource_type, criteria) do
        match = ConditionalMatch.call(resource_type, criteria, context: context)
        case match.outcome
        when :none then create_new(payload)
        when :one then update_matched(match.record, payload)
        else conditional_failure_result(match)
        end
      end
    rescue ActiveRecord::RecordNotUnique
      record_not_unique_result
    end

    # PATCH /{type}/:id with a JSON Patch (RFC 6902) document. The patch is
    # applied to the current content and the result goes through the same
    # validation/versioning path as a full update. Unlike PUT, a deleted
    # resource is 410 Gone: there is no current content to patch. A patch that
    # is well-formed but cannot be applied (missing path, failed `test` op) is
    # 422 per the FHIR spec, rather than RFC 5789's 409.
    #
    # The row stays locked from reading the content to writing the result, so a
    # concurrent write lands before (and is patched on top of) or after this one,
    # and is never overwritten with content derived from an older version.
    def patch(id, operations, if_match: nil)
      return unsupported_type_result unless entry

      record = entry[:model].find_by(id: id)
      return not_found_result(id) unless record

      record.with_lock do
        next gone_result(id) if record.deleted?

        update(id, JsonPatch.apply(record.content, operations), if_match: if_match)
      end
    rescue JsonPatch::InvalidPatch => e
      Result.failure(:bad_request, Fhir::OperationOutcome.error("structure", e.message))
    rescue JsonPatch::ApplyFailure => e
      Result.failure(:unprocessable_content, Fhir::OperationOutcome.error("processing", e.message))
    end

    def delete(id)
      return unsupported_type_result unless entry

      record = entry[:model].find_by(id: id)
      return not_found_result(id) unless record
      return Result.new(status: :no_content, resource_id: id) if record.deleted?

      repository.delete(record)
      Result.new(status: :no_content, resource_id: id)
    end

    # DELETE /{type}?{criteria}: deletes EVERY resource matching the criteria
    # (conditionalDelete: "multiple" -- e.g. an order's cascade delete via
    # `DELETE /MedicationRequest?based-on=ServiceRequest/X` in one round trip).
    # No match is a success (204) -- DELETE is idempotent, and with criteria
    # "never existed" and "already deleted" are indistinguishable. The criteria
    # themselves stay strict: an unknown parameter is a 400, never a broader
    # delete than the client asked for. All matches go or none do.
    def conditional_delete(criteria)
      return unsupported_type_result unless entry

      match = ConditionalMatch.all(resource_type, criteria, context: context)
      return conditional_failure_result(match) if %i[invalid forbidden].include?(match.outcome)

      ActiveRecord::Base.transaction { match.records.each { |record| repository.delete(record) } }
      Result.new(status: :no_content, resource_ids: match.records.map(&:id))
    end

    # POST /{type}/$validate: runs the resource through the same validator as
    # create/update without persisting anything. Per the operation's definition
    # the HTTP status is 200 whether or not the resource is valid -- the
    # OperationOutcome carries the verdict; non-200 is reserved for failures of
    # the operation itself (unparseable body, unknown type).
    #
    # `profile`, when given, checks against that specific profile URL instead
    # of the registry's default for this type (400-free: an unrecognized
    # profile URL is reported as a "not-supported" issue in the 200 outcome,
    # not a request failure). Unlike create/update, profile issues are always
    # merged in here (as long as Fhir::Profile.mode isn't :off) regardless of
    # :warn vs :enforce -- $validate never blocks anything, so there's no
    # "don't block yet" distinction to make.
    def validate(payload, profile: nil)
      return unsupported_type_result unless entry

      unless resource_type_matches?(payload)
        return Result.new(
          status: :ok, outcome: Fhir::OperationOutcome.resource_type_mismatch(resource_type, payload, code: "invalid")
        )
      end

      # The checks below read the resource as FHIR JSON, so they wait until it is.
      structure = Structure.call(payload)
      return Result.new(status: :ok, outcome: Fhir::OperationOutcome.build(structure.issues)) unless structure.valid?

      validation = entry[:validator].call(payload)
      issues = validation.issues.dup

      profile_urls, unsupported_profile = resolve_validate_profiles(profile, payload)
      if unsupported_profile
        issues << { severity: "error", code: "not-supported",
                     diagnostics: "Profile '#{profile}' is not supported by this server", expression: [] }
      else
        issues.concat(profile_urls.flat_map { |url| Fhir::Profile::Validator.call(payload, profile_url: url).issues }.uniq)
      end

      if issues.empty?
        Result.new(
          status: :ok,
          outcome: Fhir::OperationOutcome.single(
            severity: "information",
            code: "informational",
            diagnostics: "Validation successful: the resource is a valid #{resource_type}"
          )
        )
      else
        Result.new(status: :ok, outcome: Fhir::OperationOutcome.build(issues))
      end
    end

    # handling: nil (lenient, the default -- unknown parameters are silently
    # ignored per spec; what fails even so is in Fhir::Search#rejections) or
    # "strict" (Prefer: handling=strict -- any parameter, modifier, _include/_revinclude token, or _sort key this server would
    # silently drop fails the search with 400 + OperationOutcome instead).
    #
    # compartment_patient_id: confines the matches to that patient's compartment
    # (GET /Patient/{id}/{type}). Unlike `context` it is a filter the client
    # asked for, not an access boundary, so it does not restrict what _include
    # or a chain may reach.
    def search(query_string, base_url:, handling: nil, compartment_patient_id: nil)
      return unsupported_type_result unless entry

      search_params = SearchParams.parse(query_string.to_s)
      searcher = Search.new(resource_type, search_params, context: context, compartment_patient_id: compartment_patient_id)

      if handling == "strict"
        problems = strict_search_problems(searcher, search_params)
        return strict_search_failure(problems) if problems.any?
      end
      rejection = self.class.search_rejection(searcher)
      return rejection if rejection

      result = searcher.call
      # _summary=count renders no entries, so resolving includes would be wasted work.
      included =
        if search_params.summary == "count"
          []
        else
          IncludeResolver.call(
            resource_type: resource_type, records: result.records, search_params: search_params, context: context
          )
        end
      bundle = BundleBuilder.searchset(
        result: result, base_url: base_url, search_params: search_params, resource_type: resource_type,
        included: included, shaper: ResourceShaper.build(search_params),
        path: compartment_patient_id && "Patient/#{compartment_patient_id}/#{resource_type}"
      )
      Result.new(status: :ok, resource: bundle)
    end

    private

    attr_reader :resource_type, :entry, :context

    def repository
      @repository ||= Repository.new(resource_type)
    end

    # The write half of #create, past the conditional checks. Leaves
    # RecordNotUnique to the caller, outside any transaction it opened.
    def create_new(payload, id: nil)
      malformed = malformed_result(payload)
      return malformed if malformed

      # 検体番号のサーバー採番(設定時のみ)。検証の前に埋めるので、採番された値も
      # 検証を通り、保存される content にそのまま残る。
      Fhir::AccessionAssigner.assign!(resource_type, payload)

      validation = entry[:validator].call(payload)
      blocked = blocking_validation_result(validation, payload)
      return blocked if blocked

      record = id ? repository.create(payload, id: id) : repository.create(payload)
      Result.new(
        status: :created,
        resource: resource_for(record),
        location_path: "#{resource_type}/#{record.id}/_history/#{record.version_id}",
        version_id: record.version_id,
        resource_id: record.id
      )
    end

    # Per spec, a payload id that contradicts the matched resource is an error.
    def update_matched(record, payload)
      return update(record.id, payload) if payload["id"].blank? || payload["id"] == record.id

      Result.failure(
        :bad_request,
        Fhir::OperationOutcome.error(
          "invalid",
          "Resource id '#{payload['id']}' does not match the resource selected by the " \
          "conditional criteria (#{resource_type}/#{record.id})"
        )
      )
    end

    def resource_type_matches?(payload)
      payload.is_a?(Hash) && payload["resourceType"] == resource_type
    end

    def resource_for(record)
      Fhir::Meta.apply(record.content, version_id: record.version_id, last_updated: record.last_updated)
    end

    def not_found_result(id)
      Result.failure(:not_found, Fhir::OperationOutcome.not_found("#{resource_type}/#{id}"))
    end

    def gone_result(id)
      Result.failure(:gone, Fhir::OperationOutcome.gone("#{resource_type}/#{id}"))
    end

    def record_not_unique_result
      Result.failure(
        :unprocessable_content,
        Fhir::OperationOutcome.error(
          "duplicate",
          "The #{resource_type} violates a uniqueness constraint (a concurrent write may have created a duplicate)"
        )
      )
    end

    def resource_type_mismatch_result(payload)
      Result.failure(:bad_request, Fhir::OperationOutcome.resource_type_mismatch(resource_type, payload))
    end

    # The 422 Result for a payload that is not shaped like FHIR JSON, or nil.
    # Precedes everything else that reads the payload.
    def malformed_result(payload)
      structure = Structure.call(payload)
      return nil if structure.valid?

      Result.failure(:unprocessable_content, Fhir::OperationOutcome.build(structure.issues))
    end

    # Returns the 422 Result to short-circuit create/update with, or nil when
    # the write should proceed. The hand validator's errors always block; the
    # JP Core profile engine's errors only block in Fhir::Profile.mode
    # :enforce (in :warn they're logged instead, see #log_profile_warnings;
    # in :off #profile_issues is already a no-op).
    def blocking_validation_result(validation, payload)
      profile_errors = profile_issues(payload)
      log_profile_warnings(profile_errors) if Fhir::Profile.warn? && profile_errors.any?

      errors = validation.errors.dup
      errors.concat(profile_errors) if Fhir::Profile.enforce?
      return nil if errors.empty?

      issues = Fhir::ValidationResult.new(errors, validation.warnings).issues
      Result.failure(:unprocessable_content, Fhir::OperationOutcome.build(issues))
    end

    # Only registry entries whose profile was vendored by one of the IGs in
    # Fhir::Profile::DefinitionStore have a definition to check the payload
    # against (ImagingStudy/DocumentReference/Binary/Composition use base HL7
    # profiles and keep relying on their hand validator alone).
    def profile_issues(payload)
      return [] if Fhir::Profile.off?

      vendored_profiles_for(payload).flat_map { |url| Fhir::Profile::Validator.call(payload, profile_url: url).errors }.uniq
    end

    # The profiles this payload is held to -- the variants it claims in
    # meta.profile, else the type's default (Fhir::ResourceRegistry.profiles_for)
    # -- narrowed to the ones an IG actually vendored.
    def vendored_profiles_for(payload)
      Fhir::ResourceRegistry.profiles_for(payload.merge("resourceType" => resource_type))
                            .select { |url| Fhir::Profile::DefinitionStore.known_profile?(url) }
    end

    def log_profile_warnings(profile_errors)
      sample = profile_errors.first(3).map { |e| Array(e[:expression]).join(",") }.join("; ")
      more = profile_errors.size > 3 ? ", ..." : ""
      Rails.logger.info(
        "[Fhir::Profile] #{resource_type} write has #{profile_errors.size} JP Core profile issue(s) " \
        "(mode=warn, not blocked): #{sample}#{more}"
      )
    end

    # `profile` param given: valid only when it resolves to a vendored
    # definition (registry profiles and their transitive datatype/extension
    # closure -- see DefinitionStore); unresolvable is reported as
    # unsupported rather than silently ignored. No `profile` param: falls
    # back to the profiles a write of this payload would be held to
    # (#vendored_profiles_for). Returns [profile_urls, unsupported?].
    def resolve_validate_profiles(profile, payload)
      return [[], false] if Fhir::Profile.off?
      return [vendored_profiles_for(payload), false] if profile.blank?

      Fhir::Profile::DefinitionStore.known_profile?(profile) ? [[profile], false] : [[], true]
    end

    # Everything a lenient search would silently drop, phrased for the client.
    # Chained params and _has report the raw clause name, so a typo'd tail
    # ("subject.nmae") is visible as-is.
    def strict_search_problems(searcher, search_params)
      problems = searcher.unsupported_clause_names.map { |name| "search parameter '#{name}'" }

      include_tokens = search_params.includes + search_params.iterate_includes
      revinclude_tokens = search_params.revincludes + search_params.iterate_revincludes
      problems += include_tokens.reject { |t| SearchReferences.lookup(t) }.map { |t| "_include token '#{t}'" }
      problems += revinclude_tokens.reject { |t| SearchReferences.lookup(t) }.map { |t| "_revinclude token '#{t}'" }
      problems += searcher.unsupported_sort_names.map { |name| "_sort key '#{name}'" }
      problems
    end

    def strict_search_failure(problems)
      issues = problems.map do |problem|
        {
          severity: "error",
          code: "not-supported",
          diagnostics: "Unsupported #{problem} (rejected because handling=strict was requested)",
          expression: []
        }
      end
      Result.failure(:bad_request, Fhir::OperationOutcome.build(issues))
    end

    # Maps a failed ConditionalMatch to its HTTP result: unusable criteria are
    # the client's error (400), criteria reading a type outside the token's
    # scopes are 403, and ambiguous criteria are 412 Precondition Failed.
    def conditional_failure_result(match)
      status, code =
        case match.outcome
        when :invalid then %i[bad_request invalid]
        when :forbidden then %i[forbidden forbidden]
        else %i[precondition_failed multiple-matches]
        end
      Result.failure(status, Fhir::OperationOutcome.error(code, match.diagnostics))
    end

    def unsupported_type_result
      Result.failure(:bad_request, Fhir::OperationOutcome.unsupported_type(resource_type))
    end
  end
end
