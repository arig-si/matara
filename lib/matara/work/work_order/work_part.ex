defmodule Matara.Work.WorkOrder.WorkPart do
  @moduledoc false

  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Work.Events.WorkPartCreated
  alias Matara.Work.Events.WorkPartUpdated
  alias Matara.Work.WorkPartState

  @primary_key false
  embedded_schema do
    field :key, :string
    field :title, :string
    field :state, Ecto.Enum, values: WorkPartState.values(), default: :planned
    field :depends_on, {:array, :string}, default: []
  end

  @editable [:title, :state, :depends_on]

  def apply_event(%__MODULE__{} = part, %WorkPartCreated{} = event),
    do: update(part, Map.take(event, [:key, :title, :depends_on]))

  def apply_event(%__MODULE__{} = part, %WorkPartUpdated{} = event),
    do: update(part, given(event))

  def changes(%__MODULE__{} = part, params), do: change(part, given(params)).changes

  def check_dependencies(parts) do
    with :ok <- check_known(parts), do: check_loops(parts)
  end

  def check_closed(parts) do
    case for part <- parts, WorkPartState.open?(part), do: part.key do
      [] ->
        :ok

      [key] ->
        rule(
          "Work Part #{key} is not done or cancelled. " <>
            "Update it with upsert_work_parts, then call return_result again."
        )

      keys ->
        {last, rest} = List.pop_at(keys, -1)

        rule(
          "Work Parts #{Enum.join(rest, ", ")} and #{last} are not done or cancelled. " <>
            "Update them with upsert_work_parts, then call return_result again."
        )
    end
  end

  defp check_known(parts) do
    keys = MapSet.new(parts, & &1.key)

    Enum.find_value(parts, :ok, fn part ->
      case Enum.reject(part.depends_on, &(&1 in keys)) do
        [] ->
          nil

        [unknown | _] ->
          rule(
            "Work Part #{part.key} cannot depend on #{unknown}: " <>
              "your Work Item has no Work Part with that key."
          )
      end
    end)
  end

  defp check_loops([]), do: :ok

  defp check_loops(parts) do
    keys = MapSet.new(parts, & &1.key)

    case Enum.filter(parts, fn part -> Enum.any?(part.depends_on, &(&1 in keys)) end) do
      ^parts ->
        rule("Work Parts cannot depend on each other in a loop: #{describe_loop(parts)}.")

      waiting ->
        check_loops(waiting)
    end
  end

  defp describe_loop([%{key: key} | _] = parts) do
    parts
    |> Map.new(&{&1.key, &1.depends_on})
    |> find_loop(key, [])
    |> Enum.join(" -> ")
  end

  defp find_loop(dependencies, key, path) do
    if key in path do
      Enum.drop_while(Enum.reverse([key | path]), &(&1 != key))
    else
      next = Enum.find(dependencies[key], &is_map_key(dependencies, &1))
      find_loop(dependencies, next, [key | path])
    end
  end

  defp given(params) do
    params
    |> Map.take(@editable)
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp update(part, changes), do: part |> change(changes) |> apply_changes()

  defp rule(message), do: {:error, {:rule, message}}
end
