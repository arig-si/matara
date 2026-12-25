defmodule Matara.Planning.WorkPlan do
  @moduledoc false

  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.OpenApiSchema.WorkPartResponse
  alias Matara.Planning.WorkPart

  @changed "Another call changed your Work Plan at the same time, so nothing of this one was " <>
             "saved. Call upsert_work_plan again."

  schema "planning_work_plans" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :parent_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :lock_version, :integer, default: 1
    belongs_to :contributes_to_work_part, WorkPart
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

  def changed_message, do: @changed

  def changeset(work_plan, attrs, now) do
    work_plan
    |> cast(put_ids(attrs, work_plan.parts), [])
    |> cast_assoc(:parts, with: &WorkPart.changeset(&1, &2, now))
    |> validate_length(:parts, max: 100)
    |> put_order()
    |> unique_constraint(:work_item_id, error_key: :parts, message: @changed)
    |> optimistic_lock(:lock_version)
  end

  def fetch_work_part(work_plan, key) do
    case Enum.find(work_plan.parts, &(&1.key == key)) do
      nil -> {:error, {:rule, unknown_key(key, Enum.map(work_plan.parts, & &1.key))}}
      work_part -> {:ok, work_part}
    end
  end

  def check_all_work_parts_ended(work_plan) do
    case for part <- work_plan.parts, not WorkPart.ended?(part), do: part.key do
      [] ->
        :ok

      keys ->
        {:error,
         {:rule,
          "These Work Parts are not done or cancelled: #{Enum.join(keys, ", ")}. " <>
            "Update them with upsert_work_plan, then call return_result again."}}
    end
  end

  defp unknown_key(key, keys),
    do: "Your Work Plan has no Work Part with key #{key}. " <> use_instead(keys)

  defp use_instead([]),
    do: "It has no Work Parts. Add one with upsert_work_plan first, or leave work_part out."

  defp use_instead(keys),
    do:
      "It has #{to_sentence(keys)}. Use one of them, add a new one with upsert_work_plan first, " <>
        "or leave work_part out."

  defp to_sentence([key]), do: key

  defp to_sentence(keys) do
    {others, [last]} = Enum.split(keys, -1)
    "#{Enum.join(others, ", ")} and #{last}"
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

  defp put_order(%{valid?: false} = changeset), do: changeset

  defp put_order(changeset) do
    parts = get_assoc(changeset, :parts)

    with :ok <- check_known(parts),
         {:ok, ordered} <- parts |> Enum.sort_by(&get_field(&1, :position)) |> put_in_order([]) do
      put_assoc(changeset, :parts, put_positions(parts, Enum.map(ordered, &key/1)))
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

  defp put_positions(parts, keys) do
    positions = keys |> Enum.with_index() |> Map.new()

    for part <- parts, do: put_change(part, :position, positions[key(part)])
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
end
