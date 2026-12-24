defmodule Matara.Planning.WorkPlan do
  @moduledoc false

  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.OpenApiSchema.WorkPartResponse
  alias Matara.Planning.WorkPart

  schema "planning_work_plans" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :lock_version, :integer, default: 1
    has_many :parts, WorkPart, preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end

  open_api_property(key: :parts, schema: array(WorkPartResponse))

  open_api_schema(
    title: "WorkPlan",
    description: "The Work Parts a Worker keeps for its Work Item.",
    properties: [:parts],
    required: [:parts]
  )

  def changeset(work_plan, attrs, now) do
    work_plan
    |> cast(put_ids(attrs, work_plan.parts), [])
    |> cast_assoc(:parts, with: &WorkPart.changeset(&1, &2, now))
    |> validate_length(:parts, max: 100)
    |> validate_unique_keys()
    |> put_order()
  end

  def check_all_work_parts_ended(work_plan) do
    case for part <- work_plan.parts, not WorkPart.ended?(part), do: part.key do
      [] ->
        :ok

      [key] ->
        rule(
          "Work Part #{key} is not done or cancelled. " <>
            "Update it with upsert_work_plan, then call return_result again."
        )

      keys ->
        {last, rest} = List.pop_at(keys, -1)

        rule(
          "Work Parts #{Enum.join(rest, ", ")} and #{last} are not done or cancelled. " <>
            "Update them with upsert_work_plan, then call return_result again."
        )
    end
  end

  defp put_ids(%{"parts" => given} = attrs, parts) when is_list(given) do
    ids = Map.new(parts, &{&1.key, &1.id})
    given = Enum.map(given, &put_id(&1, ids))
    given_ids = for %{"id" => id} <- given, do: id
    others = for part <- parts, part.id not in given_ids, do: %{"id" => part.id}

    %{attrs | "parts" => given ++ others}
  end

  defp put_ids(attrs, _parts), do: attrs

  defp put_id(%{"key" => key} = attrs, ids), do: Map.put(attrs, "id", ids[key])
  defp put_id(attrs, _ids), do: attrs

  defp validate_unique_keys(changeset) do
    keys = for part <- get_assoc(changeset, :parts), key = key(part), do: key

    case keys -- Enum.uniq(keys) do
      [] -> changeset
      [key | _] -> add_error(changeset, :parts, "Work Part #{key} is given twice.")
    end
  end

  defp put_order(%{valid?: false} = changeset), do: changeset

  defp put_order(changeset) do
    parts = changeset |> get_assoc(:parts) |> Enum.sort_by(&get_field(&1, :position))

    with :ok <- check_known(parts), {:ok, parts} <- put_in_order(parts, []) do
      put_assoc(changeset, :parts, put_positions(parts))
    else
      {:error, message} -> add_error(changeset, :parts, message)
    end
  end

  defp check_known(parts) do
    keys = MapSet.new(parts, &key/1)

    Enum.find_value(parts, :ok, fn part ->
      if unknown = Enum.find(depends_on(part), &(&1 not in keys)) do
        {:error,
         "Work Part #{key(part)} cannot depend on #{unknown}: " <>
           "your Work Item has no Work Part with that key."}
      end
    end)
  end

  defp put_in_order([], ordered), do: {:ok, Enum.reverse(ordered)}

  defp put_in_order(waiting, ordered) do
    keys = MapSet.new(waiting, &key/1)

    case Enum.split_while(waiting, fn part -> Enum.any?(depends_on(part), &(&1 in keys)) end) do
      {_waiting, []} ->
        {:error, "Work Parts cannot depend on each other in a loop: #{describe_loop(waiting)}."}

      {before, [next | rest]} ->
        put_in_order(before ++ rest, [next | ordered])
    end
  end

  defp put_positions(parts) do
    for {part, position} <- Enum.with_index(parts), do: put_change(part, :position, position)
  end

  defp describe_loop([part | _] = parts) do
    parts
    |> Map.new(&{key(&1), depends_on(&1)})
    |> find_loop(key(part), [])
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

  defp key(part), do: get_field(part, :key)
  defp depends_on(part), do: get_field(part, :depends_on)

  defp rule(message), do: {:error, {:rule, message}}
end
