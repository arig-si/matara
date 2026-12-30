defmodule Matara.Files.Release do
  @moduledoc false

  use Oban.Worker, queue: :default

  alias Matara.Access.Scope
  alias Matara.Files

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"files" => files}}) do
    refs = Enum.map(files, &decode_ref/1)
    Files.delete_files(Scope.system(), refs)
  end

  defp decode_ref(%{"id" => id, "sha256" => digest}), do: %{id: id, sha256: digest}
  defp decode_ref(%{"sha256" => digest}), do: %{sha256: digest}
end
