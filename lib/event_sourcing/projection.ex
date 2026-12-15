defmodule EventSourcing.Projection do
  @moduledoc "A transactional read model projection of a partition."

  alias Ecto.Multi

  @enforce_keys [:name, :partition, :decode, :project]
  defstruct @enforce_keys ++ [after_commit: nil, start_from: :origin, max_failures: :infinity]

  @doc false
  def project(repo, projection, event) do
    case Multi.new() |> projection.project.(projection.decode.(event)) |> repo.transaction() do
      {:ok, changes} -> {:ok, changes}
      {:error, step, reason, _changes} -> {:error, {step, reason}}
    end
  end

  @doc false
  def after_commit(%__MODULE__{after_commit: nil}, _handled), do: :ok
  def after_commit(%__MODULE__{after_commit: fun}, handled), do: Enum.each(handled, fun)
end
