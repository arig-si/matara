defmodule Matara.Execution.FileExchange do
  @moduledoc "Files on their way between an Extension and a Workbench, kept in object storage for an hour."

  alias Matara.Execution.Workbenches
  alias Matara.Files.Storage
  alias Matara.Files.Storage.S3

  @directory "exchange"
  @lifetime_s 3_600

  def links(workbench_id) do
    case Storage.backend() do
      {S3, config} ->
        name = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        key = Enum.join([@directory, workbench_id, name], "/")

        {:ok,
         %{
           to: S3.signed_url(:put, key, @lifetime_s, config),
           from: S3.signed_url(:get, key, @lifetime_s, config)
         }}

      _disk ->
        {:error, :no_object_storage}
    end
  end

  def link?(url) do
    case Storage.backend() do
      {S3, config} -> String.starts_with?(url, "#{S3.url(@directory, config)}/")
      _disk -> false
    end
  end

  def delete_old do
    case Storage.backend() do
      {S3, config} ->
        with {:ok, objects} <- S3.list(@directory, config) do
          recorded = MapSet.new(Workbenches.list(), &to_string(&1.id))
          cutoff = DateTime.shift(DateTime.utc_now(), second: -@lifetime_s)

          for %{key: key} = object <- objects, old?(object, recorded, cutoff) do
            S3.delete_object(key, config)
          end

          :ok
        end

      _disk ->
        :ok
    end
  end

  defp old?(%{key: key, last_modified: last_modified}, recorded, cutoff) do
    [@directory, workbench_id | _name] = String.split(key, "/")
    workbench_id not in recorded or DateTime.before?(last_modified, cutoff)
  end
end
