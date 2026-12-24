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

  def upsert_parts(work_plan, attrs, now) do
    with {:ok, parts} <- put_parts(work_plan.parts, attrs, now),
         :ok <- check_known(parts),
         {:ok, parts} <- put_in_order(parts, []),
         do: {:ok, work_plan |> change() |> put_assoc(:parts, put_positions(parts))}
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

  defp put_parts(parts, attrs, now) do
    attrs
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, Enum.map(parts, &change/1)}, fn {attrs, index}, {:ok, parts} ->
      case put_part(parts, attrs || %{}, now) do
        {:error, %Ecto.Changeset{} = changeset} -> {:halt, {:error, at_index(changeset, index)}}
        {:error, reason} -> {:halt, {:error, reason}}
        {:ok, parts} -> {:cont, {:ok, parts}}
      end
    end)
  end

  defp put_part(parts, attrs, now) do
    case Enum.split_while(parts, &(key(&1) != attrs["key"])) do
      {parts, []} ->
        with :ok <- check_title(attrs),
             {:ok, part} <- change_part(%WorkPart{}, attrs, now),
             do: {:ok, parts ++ [part]}

      {before, [part | rest]} ->
        with {:ok, part} <- change_part(part, attrs, now), do: {:ok, before ++ [part | rest]}
    end
  end

  defp change_part(part, attrs, now) do
    changeset = WorkPart.changeset(part, attrs, now)
    if changeset.valid?, do: {:ok, changeset}, else: {:error, changeset}
  end

  defp check_title(%{"key" => key} = attrs)
       when is_binary(key) and key != "" and not is_map_key(attrs, "title"),
       do: rule("Work Part #{key} is new, so it needs a title.")

  defp check_title(_attrs), do: :ok

  defp at_index(changeset, index) do
    update_in(changeset.errors, fn errors ->
      for {field, {message, opts}} <- errors,
          do: {field, {message, Keyword.put(opts, :path, "parts[#{index}].#{field}")}}
    end)
  end

  defp check_known(parts) do
    keys = MapSet.new(parts, &key/1)

    Enum.find_value(parts, :ok, fn part ->
      if unknown = Enum.find(depends_on(part), &(&1 not in keys)) do
        rule(
          "Work Part #{key(part)} cannot depend on #{unknown}: " <>
            "your Work Item has no Work Part with that key."
        )
      end
    end)
  end

  defp put_in_order([], ordered), do: {:ok, Enum.reverse(ordered)}

  defp put_in_order(waiting, ordered) do
    keys = MapSet.new(waiting, &key/1)

    case Enum.split_while(waiting, fn part -> Enum.any?(depends_on(part), &(&1 in keys)) end) do
      {_waiting, []} ->
        rule("Work Parts cannot depend on each other in a loop: #{describe_loop(waiting)}.")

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
