defmodule Matara.Work.Events.Codec do
  @moduledoc """
  Maps the Work context's event structs to `Matara.EventStore.EventData` and
  back from `Matara.EventStore.RecordedEvent`.
  """

  alias Matara.EventStore.{EventData, RecordedEvent}
  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}

  @modules %{
    "work_order.created" => WorkOrderCreated,
    "work_order.submitted" => WorkOrderSubmitted,
    "work_item.created" => WorkItemCreated
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Map.from_struct(event)}

  def decode(%RecordedEvent{event_type: type, data: data}) do
    module = Map.fetch!(@modules, type)
    fields = module.__struct__() |> Map.from_struct() |> Map.keys()

    module
    |> struct!(Map.new(fields, &{&1, Map.get(data, Atom.to_string(&1))}))
    |> cast()
  end

  defp cast(%WorkOrderCreated{due_on: due_on} = event) when is_binary(due_on),
    do: %{event | due_on: Date.from_iso8601!(due_on)}

  defp cast(event), do: event
end
