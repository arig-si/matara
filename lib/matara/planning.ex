defmodule Matara.Planning do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Input
  alias Matara.Planning.WorkPart
  alias Matara.Repo
  alias Matara.Work

  @upsert_limit 100
  @upsert_states ~w(in_handoff pushed_back in_work)

  def list_work_parts(%Scope{} = scope, work_item_id) do
    with {:ok, item} <- fetch_work_item(scope, work_item_id, "list"),
         do: {:ok, work_parts(item.id)}
  end

  def upsert_work_parts(%Scope{} = scope, work_item_id, %{"parts" => parts})
      when is_list(parts) and length(parts) <= @upsert_limit do
    with {:ok, item} <- fetch_work_item(scope, work_item_id, "change"),
         :ok <- check_state(item) do
      Repo.transact(fn ->
        with {:ok, _saved} <- save_all(item.id, parts),
             work_parts = work_parts(item.id),
             :ok <- WorkPart.check_dependencies(work_parts),
             do: {:ok, work_parts}
      end)
    end
  end

  def upsert_work_parts(%Scope{}, _work_item_id, _attrs),
    do: Input.invalid_input(:parts, "must be an array of at most #{@upsert_limit} parts")

  def check_work_parts_done_or_cancelled(scope, work_item_id) do
    with {:ok, %{state: "in_work"} = item} <- Work.fetch_work_item(work_item_id),
         true <- Work.worker?(item, scope) do
      item.id |> work_parts() |> WorkPart.check_done_or_cancelled()
    else
      _left_to_work -> :ok
    end
  end

  defp fetch_work_item(scope, work_item_id, action) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id) do
      if Work.worker?(item, scope),
        do: {:ok, item},
        else:
          {:error,
           {:forbidden,
            "Only the Worker of Work Item #{item.id} can #{action} the Work Parts of it."}}
    end
  end

  defp check_state(%{state: state}) when state in @upsert_states, do: :ok

  defp check_state(item) do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{item.state}. You can only upsert_work_parts while it is " <>
        "#{Enum.join(@upsert_states, " or ")}."}}
  end

  defp work_parts(work_item_id),
    do: Repo.all(from WorkPart, where: [work_item_id: ^work_item_id], order_by: :id)

  defp save_all(work_item_id, parts) do
    now = DateTime.utc_now(:second)
    saved = Map.new(work_parts(work_item_id), &{&1.key, &1})

    parts
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, saved}, fn {attrs, index}, {:ok, saved} ->
      attrs = attrs || %{}
      new = %WorkPart{work_item_id: work_item_id}

      case saved |> Map.get(attrs["key"], new) |> save(attrs, now) do
        {:ok, work_part} -> {:cont, {:ok, Map.put(saved, work_part.key, work_part)}}
        {:error, %Ecto.Changeset{} = changeset} -> {:halt, {:error, at_index(changeset, index)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp save(%WorkPart{id: nil}, %{"key" => key} = attrs, _now)
       when is_binary(key) and key != "" and not is_map_key(attrs, "title"),
       do: {:error, {:rule, "Work Part #{key} is new, so it needs a title."}}

  defp save(work_part, attrs, now),
    do: work_part |> WorkPart.changeset(attrs, now) |> Repo.insert_or_update()

  defp at_index(changeset, index) do
    update_in(changeset.errors, fn errors ->
      for {field, {message, opts}} <- errors,
          do: {field, {message, Keyword.put(opts, :path, "parts[#{index}].#{field}")}}
    end)
  end
end
