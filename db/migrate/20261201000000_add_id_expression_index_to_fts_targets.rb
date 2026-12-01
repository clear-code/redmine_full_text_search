# For auto load
FullTextSearch::Migration

class AddIdExpressionIndexToFtsTargets < ActiveRecord::Migration[6.1]
  INDEX_NAME = "index_fts_targets_on_id_expression"

  def up
    return unless Redmine::Database.postgresql?

    if FullTextSearch::Partition.partitioned?
      execute(<<~SQL)
        CREATE UNIQUE INDEX IF NOT EXISTS #{INDEX_NAME}
          ON fts_targets (((id + 0)), registered_at);
      SQL
    else
      execute(<<~SQL)
        CREATE UNIQUE INDEX IF NOT EXISTS #{INDEX_NAME}
          ON fts_targets (((id + 0)));
      SQL
    end
    FullTextSearch::Target.reset_id_expression_index_cache!
  end

  def down
    return unless Redmine::Database.postgresql?

    execute("DROP INDEX IF EXISTS #{INDEX_NAME};")
    FullTextSearch::Target.reset_id_expression_index_cache!
  end
end
