defmodule Matara.Repo.Migrations.AddCustomerSnapshotIndexes do
  use Ecto.Migration

  def change do
    create index(:work_items, [:order_id, :id],
             name: :work_items_order_trouble_index,
             where: """
             state NOT IN ('accepted', 'cancelled') AND
             (held_kind IS NOT NULL OR actual->>'value' IN ('crashed', 'waiting')
              OR jsonb_typeof(not_responding) = 'object')
             """
           )

    create index(:history_events, [:order_id, :item_id, "(detail->>'question_id')", :at],
             name: :history_events_question_asked_evidence_index,
             where: "kind = 'question_asked'"
           )

    # Match the related-record exclusions in CustomerTrouble.hold/1.
    create index(:history_events, [:item_id, :order_id, :seq],
             name: :history_events_item_mutation_index,
             include: [:at],
             where: """
             kind NOT IN ('question_asked', 'question_answered', 'question_closed',
               'repository_created', 'work_order_changed', 'approval_request_raised',
               'approval_request_answered', 'approval_request_closed', 'approval_untranslatable')
             """
           )
  end
end
