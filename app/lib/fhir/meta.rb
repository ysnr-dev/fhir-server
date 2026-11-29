module Fhir
  # Injects meta.versionId / meta.lastUpdated / meta.profile into a FHIR resource
  # hash at render time (not persisted -- Fhir::Repository strips client-supplied
  # meta on write). meta.profile is resolved from Fhir::ResourceRegistry rather
  # than stored, so a profile URL change (e.g. a JP Core version bump) applies to
  # every resource, including past versions rendered via _history/vread, without
  # a data migration. The one stored part is a claim to a profile VARIANT
  # (ResourceRegistry.profiles_for), which then stands in for the default.
  module Meta
    module_function

    def apply(resource, version_id:, last_updated:)
      resource = resource.deep_dup
      meta = {
        "versionId" => version_id.to_s,
        "lastUpdated" => last_updated.utc.iso8601(3)
      }
      profiles = ResourceRegistry.profiles_for(resource)

      resource["meta"] = (resource["meta"] || {}).except("profile").merge(meta)
      resource["meta"]["profile"] = profiles if profiles.any?
      resource
    end
  end
end
