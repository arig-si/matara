defmodule ACP2.Background do
  @moduledoc false
  use Ecto.Type

  import Ecto.Changeset, only: [apply_action: 2]

  alias ACP2.BackgroundWork

  def type, do: {:array, :map}

  def cast(items) when is_list(items) do
    works = Enum.map(items, &read/1)
    {:ok, if(Enum.all?(works), do: works)}
  end

  def cast(_unreadable), do: {:ok, nil}

  def embed_as(_format), do: :dump

  def load(items), do: {:ok, Enum.map(items, &Ecto.embedded_load(BackgroundWork, &1, :json))}

  def dump(works), do: {:ok, Enum.map(works, &Ecto.embedded_dump(&1, :json))}

  defp read(%{} = item) do
    case %BackgroundWork{} |> BackgroundWork.changeset(item) |> apply_action(:parse) do
      {:ok, work} -> work
      {:error, _changeset} -> nil
    end
  end

  defp read(_not_an_object), do: nil
end
