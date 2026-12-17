defmodule Matara.Work.EntryTexts do
  @moduledoc false

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.Text

  def put_texts(entries) do
    ids = for entry <- entries, {_name, id} <- text_ids(entry), uniq: true, do: id
    bodies = Repo.all(from text in Text, where: text.id in ^ids, select: {text.id, text.body})
    bodies = Map.new(bodies)

    Enum.map(entries, fn entry ->
      %{entry | texts: Map.new(text_ids(entry), fn {name, id} -> {name, bodies[id]} end)}
    end)
  end

  defp text_ids(entry) do
    for {field, id} <- entry.detail,
        name = text_name(to_string(field)),
        do: {name, id}
  end

  defp text_name("text_id"), do: "text"

  defp text_name(field) do
    case String.split(field, "_text_id") do
      [name, ""] -> name
      _ -> nil
    end
  end
end
