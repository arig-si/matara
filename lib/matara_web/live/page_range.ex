defmodule MataraWeb.PageRange do
  @moduledoc false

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
