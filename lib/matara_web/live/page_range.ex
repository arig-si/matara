defmodule MataraWeb.PageRange do
  @moduledoc false

  import Phoenix.LiveView, only: [stream: 3, stream_delete: 3, stream_insert: 4]

  def load(%{} = range, true, read), do: more(range, read)
  def load(range, _more?, read), do: refresh(range, read)

  # Keep as many pages as the reader has opened. Re-reading the final page
  # also picks up newly appended records and updates its continuation cursor.
  defp refresh(range, read) do
    pages = if range, do: range.pages, else: 1
    refresh_pages(read, pages, %{}, [])
  end

  defp more(%{next_after: nil} = range, _read), do: {:ok, range}

  defp more(range, read) do
    with {:ok, page} <- read.(%{"after" => range.next_after}) do
      {:ok, %{data: range.data ++ page.data, next_after: page.next_after, pages: range.pages + 1}}
    end
  end

  defp refresh_pages(read, remaining, params, chunks) do
    with {:ok, page} <- read.(params) do
      chunks = [page.data | chunks]

      if remaining == 1 or is_nil(page.next_after) do
        {:ok,
         %{
           data: chunks |> Enum.reverse() |> Enum.concat(),
           next_after: page.next_after,
           pages: length(chunks)
         }}
      else
        refresh_pages(read, remaining - 1, %{"after" => page.next_after}, chunks)
      end
    end
  end

  def stream_rows(socket, name, nil, current, _key), do: stream(socket, name, current.data)

  def stream_rows(socket, name, previous, current, key) do
    old = Map.new(previous.data, &{key.(&1), &1})
    visible_ids = MapSet.new(current.data, key)

    socket =
      Enum.reduce(old, socket, fn {id, row}, acc ->
        if MapSet.member?(visible_ids, id), do: acc, else: stream_delete(acc, name, row)
      end)

    current.data
    |> Enum.with_index()
    |> Enum.reduce(socket, fn {row, index}, socket ->
      case Map.fetch(old, key.(row)) do
        {:ok, ^row} -> socket
        {:ok, _previous_row} -> stream_insert(socket, name, row, update_only: true)
        :error -> stream_insert(socket, name, row, at: index)
      end
    end)
  end

  def map(records, read) do
    records
    |> Enum.reduce_while({:ok, []}, fn record, {:ok, acc} ->
      case read.(record) do
        {:ok, row} -> {:cont, {:ok, [row | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end
end
