# 版を省いた canonical の検索(questionnaire=<url> がすべての版に当たる)用。`<url>|%` の前方一致は
# DB の照合順序が C 以外だと既定の btree では引けないので、text_pattern_ops で索引する。
class AddCanonicalPrefixIndexToQuestionnaireResponses < ActiveRecord::Migration[7.0]
  disable_ddl_transaction!

  def change
    add_index :questionnaire_responses, :questionnaire_canonical,
              name: "index_questionnaire_responses_on_canonical_prefix",
              opclass: :text_pattern_ops, algorithm: :concurrently
  end
end
