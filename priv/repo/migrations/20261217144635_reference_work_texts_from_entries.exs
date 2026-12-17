defmodule Matara.Repo.Migrations.ReferenceWorkTextsFromEntries do
  use Ecto.Migration

  @tables [:work_order_history_entries, :work_item_inbox_entries]
  @columns ~w(ask_text_id answer_text_id reason_text_id reasons_text_id reply_text_id request_text_id acceptance_text_id result_text_id understanding_text_id)a

  def up do
    set = Enum.map_join(@columns, ", ", &"#{&1} = (detail->>'#{key(&1)}')::uuid")
    keys = Enum.map_join(@columns, ", ", &"'#{key(&1)}'")

    for table <- @tables do
      alter table(table) do
        for column <- @columns, do: add(column, references(:work_texts, type: :uuid))
      end

      execute "UPDATE #{table} SET #{set}, detail = detail - ARRAY[#{keys}]"
    end
  end

  def down do
    pairs = Enum.map_join(@columns, ", ", &"'#{key(&1)}', #{&1}")

    for table <- @tables do
      execute "UPDATE #{table} SET detail = detail || jsonb_strip_nulls(jsonb_build_object(#{pairs}))"

      alter table(table) do
        for column <- @columns, do: remove(column)
      end
    end
  end

  defp key(:ask_text_id), do: :text_id
  defp key(column), do: column
end
