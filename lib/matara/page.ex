defmodule Matara.Page do
  @moduledoc false

  import Ecto.Changeset
  import Ecto.Query

  alias Matara.Input
  alias Matara.Repo

  @nil_uuid "00000000-0000-0000-0000-000000000000"

  def paginate(query, key, attrs, project, cursor_type \\ :id, direction \\ :asc) do
    with {:ok, %{limit: limit} = page} <- params(attrs, cursor_type) do
      query =
        case Map.get(page, :after) do
          nil -> query
          cursor when direction == :desc -> where(query, [row], field(row, ^key) < ^cursor)
          cursor -> where(query, [row], field(row, ^key) > ^cursor)
        end

      query
      |> order_by([row], [{^direction, field(row, ^key)}])
      |> entries(key, limit, project)
    end
  end

  def map_page({:ok, page}, project) do
    page.data
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, data} ->
      case project.(entry) do
        {:ok, projected} -> {:cont, {:ok, [projected | data]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, data} -> {:ok, %{page | data: Enum.reverse(data)}}
      {:error, _} = error -> error
    end
  end

  def map_page({:error, _} = error, _project), do: error

  def paginate_list(sorted_entries, attrs, cursor_type) do
    with {:ok, %{after: cursor, limit: limit}} <- params(attrs, cursor_type) do
      {data, rest} =
        sorted_entries |> Enum.drop_while(&(cursor != nil and &1 <= cursor)) |> Enum.split(limit)

      {:ok, %{data: data, next_after: if(rest != [], do: List.last(data))}}
    end
  end

  def paginate_by_seq(query, attrs, direction, project) do
    with {:ok, %{after: after_seq, limit: limit}} <- params(attrs, :seq),
         {:ok, before_seq} <- before_cursor(attrs["before"]) do
      query = where(query, [event], event.seq > ^after_seq)
      query = if before_seq, do: where(query, [event], event.seq < ^before_seq), else: query

      with {:ok, page} <-
             query
             |> order_by([event], [{^direction, event.seq}])
             |> entries(:seq, limit, project) do
        case direction do
          :asc -> {:ok, page}
          :desc -> {:ok, %{data: page.data, next_after: nil, next_before: page.next_after}}
        end
      end
    end
  end

  defp before_cursor(nil), do: {:ok, nil}

  defp before_cursor(value) do
    case Input.parse_counter(value, 1..Input.max_bigint()) do
      {:ok, cursor} -> {:ok, cursor}
      :error -> Input.invalid_input(:before, "is invalid")
    end
  end

  def paginate_siblings(query, parent_key, attrs, project) do
    with {:ok, %{after: cursor, limit: limit}} <- params(attrs, :id),
         {:ok, query} <- after_sibling(query, parent_key, cursor) do
      query
      |> order_by([row], [
        coalesce(field(row, ^parent_key), type(^@nil_uuid, :binary_id)),
        row.position,
        row.name,
        row.id
      ])
      |> entries(:id, limit, project)
    end
  end

  defp after_sibling(query, _parent_key, nil), do: {:ok, query}

  defp after_sibling(query, parent_key, cursor) do
    case Repo.get(query, cursor) do
      nil ->
        {:error, :not_found}

      row ->
        parent_id = Map.fetch!(row, parent_key) || @nil_uuid

        {:ok,
         where(
           query,
           [candidate],
           {coalesce(field(candidate, ^parent_key), type(^@nil_uuid, :binary_id)),
            candidate.position, candidate.name, candidate.id} >
             {type(^parent_id, :binary_id), ^row.position, ^row.name, type(^row.id, :binary_id)}
         )}
    end
  end

  defp entries(query, key, limit, project) do
    {entries, rest} = query |> limit(^(limit + 1)) |> Repo.all() |> Enum.split(limit)
    cursor = if rest != [], do: Map.fetch!(List.last(entries), key)
    {:ok, %{data: Enum.map(entries, project), next_after: cursor}}
  end

  defp params(attrs, cursor_type) do
    {cursor, type} =
      case cursor_type do
        :id -> {nil, Ecto.UUID}
        :seq -> {0, :integer}
        %Regex{} -> {nil, :string}
      end

    changeset =
      {%{after: cursor, limit: 50}, %{after: type, limit: :integer}}
      |> cast(attrs, [:after, :limit], empty_values: [])
      |> validate_required(:limit)
      |> validate_number(:limit, greater_than_or_equal_to: 1, less_than_or_equal_to: 100)

    changeset =
      case cursor_type do
        :id ->
          validate_change(changeset, :after, fn :after, _id ->
            case Input.parse_uuid(Map.get(attrs, "after", Map.get(attrs, :after))) do
              {:ok, _id} -> []
              :error -> [after: "is invalid"]
            end
          end)

        :seq ->
          changeset
          |> validate_required(:after)
          |> validate_number(:after,
            greater_than_or_equal_to: 0,
            less_than_or_equal_to: Input.max_bigint()
          )

        %Regex{} = pattern ->
          validate_format(changeset, :after, pattern)
      end

    apply_action(changeset, :validate)
  end
end
