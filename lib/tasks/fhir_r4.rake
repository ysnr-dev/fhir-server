require_relative "support/ig_vendor"

# Downloads the FHIR R4 core package and vendors the two things the app needs
# from the base definitions, each as one small table per registered resource
# type:
#
#   vendor_summary    which elements are marked isSummary, for `_summary=true`
#                     (Fhir::SummaryElements)
#   vendor_structure  the JSON shape of every element -- repeating or not, and
#                     its type -- for Fhir::Structure
#
# The IG snapshots under vendor/jp_core and vendor/jaspehr cannot stand in: they
# carry no isSummary, do not expand datatypes (HumanName, Reference, ...), and
# the base-profiled types (Task, Group, ...) are not vendored at all.
#
# Re-run both whenever Fhir::ResourceRegistry gains a resource type.
namespace :fhir_r4 do
  desc "Download the FHIR R4 core package and vendor the summary-element table into vendor/fhir_r4/"
  task vendor_summary: :environment do
    FhirR4Package.vendor("summary_elements.json") do |package|
      Fhir::ResourceRegistry.types.sort.to_h { |type| [type, FhirR4Summary.tree(package.definition(type))] }
    end
  end

  desc "Download the FHIR R4 core package and vendor the element-structure table into vendor/fhir_r4/"
  task vendor_structure: :environment do
    FhirR4Package.vendor("structure.json") do |package|
      FhirR4Structure.table(Fhir::ResourceRegistry.types, package)
    end
  end
end

# The downloaded core package, and the envelope both tables are written in.
class FhirR4Package
  def self.vendor(file_name)
    version = ENV.fetch("FHIR_R4_PACKAGE_VERSION", "4.0.1")
    package_url = ENV.fetch("FHIR_R4_PACKAGE_URL", "https://packages.fhir.org/hl7.fhir.r4.core/#{version}")

    puts "Downloading #{package_url} ..."
    types = yield new(IgVendor.extract_package(IgVendor.download(package_url)))

    path = Rails.root.join("vendor", "fhir_r4", file_name)
    FileUtils.mkdir_p(path.dirname)
    File.write(
      path,
      JSON.pretty_generate("_meta" => { "package_version" => version, "source" => package_url }, "types" => types) + "\n"
    )
    puts "Wrote #{path} (#{types.size} types)"
  end

  def initialize(files)
    @files = files
  end

  def definition(type)
    @files.fetch("StructureDefinition-#{type}.json") { raise "StructureDefinition for #{type} not found in the package" }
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

# Turns the base snapshots into one flat table of JSON shapes, covering the
# given resource types, their backbone elements, and every datatype reachable
# from them:
#
#   "Patient"         => { "active" => "boolean", "name" => "HumanName[]", "contact" => "Patient.contact[]", ... }
#   "Patient.contact" => { "relationship" => "CodeableConcept[]", ... }
#   "HumanName"       => { "family" => "string", "given" => "string[]", ... }
#
# "[]" marks a repeating element. The type is a key of the table, or a primitive
# ("string", "boolean", "integer", "decimal": all that JSON tells apart), or
# "Resource" for a contained resource. A choice element is listed under each of
# its JSON names (deceasedBoolean, deceasedDateTime).
module FhirR4Structure
  JSON_PRIMITIVES = {
    "boolean" => "boolean", "decimal" => "decimal",
    "integer" => "integer", "unsignedInt" => "integer", "positiveInt" => "integer"
  }.freeze

  module_function

  def table(resource_types, package)
    queue = resource_types.dup
    shapes = {}
    until queue.empty?
      type = queue.shift
      next if shapes.key?(type)

      shapes.merge!(shapes_of(package.definition(type), package))
      queue.concat(shapes.values.flat_map(&:values).map { |shape| shape.delete_suffix("[]") }.uniq.reject do |name|
        shapes.key?(name) || name == "Resource" || %w[string boolean integer decimal].include?(name)
      end)
    end
    shapes.sort.to_h
  end

  def shapes_of(definition, package)
    root, *elements = definition.dig("snapshot", "element")
    shapes = { root["path"] => {} }
    elements.each do |element|
      parent, _dot, name = element["path"].rpartition(".")
      suffix = element["max"] == "1" ? "" : "[]"
      # "0" is an element a type inherits but forbids; leaving it out makes it
      # an unknown element like any other.
      next if element["max"] == "0"

      shapes[parent] ||= {}
      json_names(element, name, package).each { |json_name, type| shapes[parent][json_name] = type + suffix }
    end
    shapes
  end

  def json_names(element, name, package)
    return { name => element["contentReference"].delete_prefix("#") } if element["contentReference"]

    codes = element.fetch("type").map { |type| type["code"] }
    unless name.end_with?("[x]")
      return { name => element["path"] } if codes.intersect?(%w[BackboneElement Element])

      return { name => shape_name(codes.first, package) }
    end

    stem = name.delete_suffix("[x]")
    codes.to_h { |code| [stem + code[0].upcase + code[1..], shape_name(code, package)] }
  end

  def shape_name(code, package)
    return "string" if code.start_with?("http://hl7.org/fhirpath/") # id, Extension.url
    return "Resource" if code == "Resource"
    return code unless package.definition(code)["kind"] == "primitive-type"

    JSON_PRIMITIVES.fetch(code, "string")
  end
end
