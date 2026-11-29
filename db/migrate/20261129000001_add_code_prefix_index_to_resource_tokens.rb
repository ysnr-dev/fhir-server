# token の :below(コードの前方一致)用。DB の照合順序が C 以外だと既定の btree は
# LIKE 'abc%' に使えないので、code を text_pattern_ops で索引する。
class AddCodePrefixIndexToResourceTokens < ActiveRecord::Migration[7.0]
  disable_ddl_transaction!

  def change
    add_index :resource_tokens, [:resource_type, :param_name, :code],
              name: "index_resource_tokens_on_code_prefix",
              opclass: { code: :text_pattern_ops },
              algorithm: :concurrently
  end
end
