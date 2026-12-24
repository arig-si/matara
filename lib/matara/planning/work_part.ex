defmodule Matara.Planning.WorkPart do
  @moduledoc false

  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Text

  @open_states [:planned, :started]
  @ended_states [:done, :cancelled]
  @states @open_states ++ @ended_states

  schema "planning_work_parts" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :key, :string
    field :title, :string
    field :state, Ecto.Enum, values: @states, default: :planned
    field :depends_on, {:array, :string}, default: []
    field :started_at, :utc_datetime
    field :ended_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  open_api_property(key: :key, schema: required_text(64))
  open_api_property(key: :title, schema: required_text(1_000))
  open_api_property(key: :state, schema: enum(Enum.map(@states, &Atom.to_string/1)))
  open_api_property(key: :depends_on, schema: array(required_text(64)))

  @fields ~w(key title state depends_on)a

  open_api_schema(
    title: "WorkPart",
    description: "A step a Worker plans toward the result of its Work Item.",
    properties: @fields,
    required: @fields
  )

  def changeset(work_part, attrs, now) do
    work_part
    |> cast(attrs, @fields, empty_values: [])
    |> validate_required(@fields)
    |> Text.validate(:key, 64, :nonempty_string)
    |> Text.validate(:title, 1_000, :nonempty_string)
    |> validate_change(:depends_on, &validate_keys/2)
    |> put_times(now)
    |> unique_constraint(:key, name: :planning_work_parts_work_item_id_key_index)
  end

  def check_dependencies(work_parts) do
    with :ok <- check_known(work_parts), do: check_loops(work_parts)
  end

  def check_done_or_cancelled(work_parts) do
    case for work_part <- work_parts, work_part.state in @open_states, do: work_part.key do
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

  defp validate_keys(field, keys),
    do: Enum.flat_map(keys, &Text.errors(field, &1 || "", :nonempty_string, 64))

  defp put_times(changeset, now) do
    case fetch_change(changeset, :state) do
      {:ok, :started} -> changeset |> put_started_at(now) |> put_change(:ended_at, nil)
      {:ok, state} when state in @ended_states -> put_change(changeset, :ended_at, now)
      {:ok, _planned} -> put_change(changeset, :ended_at, nil)
      :error -> changeset
    end
  end

  defp put_started_at(%{data: %{started_at: nil}} = changeset, now),
    do: put_change(changeset, :started_at, now)

  defp put_started_at(changeset, _now), do: changeset

  defp check_known(work_parts) do
    keys = MapSet.new(work_parts, & &1.key)

    Enum.find_value(work_parts, :ok, fn work_part ->
      case Enum.reject(work_part.depends_on, &(&1 in keys)) do
        [] ->
          nil

        [unknown | _] ->
          rule(
            "Work Part #{work_part.key} cannot depend on #{unknown}: " <>
              "your Work Item has no Work Part with that key."
          )
      end
    end)
  end

  defp check_loops([]), do: :ok

  defp check_loops(work_parts) do
    keys = MapSet.new(work_parts, & &1.key)

    case Enum.filter(work_parts, fn part -> Enum.any?(part.depends_on, &(&1 in keys)) end) do
      ^work_parts ->
        rule("Work Parts cannot depend on each other in a loop: #{describe_loop(work_parts)}.")

      waiting ->
        check_loops(waiting)
    end
  end

  defp describe_loop([%{key: key} | _] = work_parts) do
    work_parts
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

  defp rule(message), do: {:error, {:rule, message}}
end
