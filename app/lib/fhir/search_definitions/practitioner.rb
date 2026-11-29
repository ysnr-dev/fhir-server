module Fhir
  module SearchDefinitions
    module Practitioner
      PARAMS = {
        "identifier" => { type: :identifier },
        "name"       => { type: :string, column: :name_text, word_boundary: true, fold_kana: true },
        "family"     => { type: :string, column: :family },
        "given"      => { type: :string, column: :given, word_boundary: true },
        "gender"     => { type: :token, column: :gender },
        "birthdate"  => { type: :date, column: :birth_date },
        "active"     => { type: :boolean, column: :active }
      }.freeze
    end
  end
end
