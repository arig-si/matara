defmodule Matara.Work.Projections.WorkParts do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkPartCreated
  alias Matara.Work.Events.WorkPartUpdated
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkPart

  def projection do
    %Projection{
      name: "work_parts",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2
    }
  end

  defp project(multi, %WorkPartCreated{} = event) do
    Multi.insert(
      multi,
      {WorkPart, event.work_item_id, event.key, :created},
      %WorkPart{
        work_item_id: event.work_item_id,
        key: event.key,
        position: event.position,
        title: event.title,
        state: "planned",
        depends_on: event.depends_on
      },
      on_conflict: :nothing,
      conflict_target: [:work_item_id, :key]
    )
  end

  defp project(multi, %WorkPartUpdated{} = event) do
    changes =
      for {field, value} <- [
            title: event.title,
            state: event.state && to_string(event.state),
            depends_on: event.depends_on
          ],
          not is_nil(value),
          do: {field, value}

    Multi.update_all(
      multi,
      {WorkPart, event.work_item_id, event.key, :updated},
      from(part in WorkPart,
        where: part.work_item_id == ^event.work_item_id and part.key == ^event.key
      ),
      set: changes
    )
  end

  defp project(multi, _event), do: multi
end
