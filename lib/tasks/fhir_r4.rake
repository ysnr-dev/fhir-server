require_relative "support/ig_vendor"

# Downloads the FHIR R4 core package and vendors the one thing the app needs
# from the base definitions: which elements of each registered resource type
# are marked isSummary (ElementDefinition.isSummary), for `_summary=true`
# (Fhir::SummaryElements). The IG snapshots under vendor/jp_core and
# vendor/jaspehr are trimmed to what the profile validator reads and carry no
# isSummary, and the base-profiled types (Task, Group, ...) are not vendored at
# all -- hence a separate, much smaller file.
#
# Re-run whenever Fhir::ResourceRegistry gains a resource type.
namespace :fhir_r4 do
  desc "Download the FHIR R4 core package and vendor the summary-element table into vendor/fhir_r4/"
  task vendor_summary: :environment do
    version = ENV.fetch("FHIR_R4_PACKAGE_VERSION", "4.0.1")
    package_url = ENV.fetch("FHIR_R4_PACKAGE_URL", "https://packages.fhir.org/hl7.fhir.r4.core/#{version}")

    puts "Downloading #{package_url} ..."
    files = IgVendor.extract_package(IgVendor.download(package_url))

    types = Fhir::ResourceRegistry.types.sort.to_h do |type|
      definition = files.fetch("StructureDefinition-#{type}.json") do
        raise "StructureDefinition for #{type} not found in the package"
      end
      [type, FhirR4Summary.tree(definition)]
    end

    vendor_root = Rails.root.join("vendor", "fhir_r4")
    FileUtils.mkdir_p(vendor_root)
    File.write(
      vendor_root.join("summary_elements.json"),
      JSON.pretty_generate("_meta" => { "package_version" => version, "source" => package_url }, "types" => types) + "\n"
    )
    puts "Wrote #{vendor_root.join('summary_elements.json')} (#{types.size} resource types)"
  end
end

# Turns a base StructureDefinition snapshot into the nested summary table:
#   { "identifier" => true, "deceased[x]" => true, "link" => { "other" => true, "type" => true } }
# `true` keeps the element whole; a Hash keeps only the listed children.
module FhirR4Summary
  module_function

  def tree(definition)
    elements = Array(definition.dig("snapshot", "element"))
    children_of(elements, definition.fetch("type"))
  end

  # An element is kept only when it is itself isSummary -- a summary child of a
  # non-summary parent (Provenance.agent.type) never surfaces, because the
  # parent is dropped.
  def children_of(elements, parent_path)
    depth = parent_path.count(".") + 1
    direct = elements.select do |element|
      path = element["path"]
      path.start_with?("#{parent_path}.") && path.count(".") == depth && element["isSummary"]
    end

    direct.to_h do |element|
      [element["path"].split(".").last, subtree(elements, element)]
    end
  end

  # Only backbone elements are narrowed further: a datatype (HumanName,
  # Reference, ...) is kept whole. A backbone that marks none of its children
  # isSummary is kept whole too -- narrowing it would leave an empty object,
  # which is not valid FHIR. contentReference elements reuse another element's
  # definition and are likewise kept whole.
  def subtree(elements, element)
    codes = Array(element["type"]).map { |type| type["code"] }
    return true unless codes.intersect?(%w[BackboneElement Element])

    children = children_of(elements, element["path"])
    children.empty? ? true : children
  end
end
