defmodule Matara.Work.Attachments do
  @moduledoc false

  import Ecto.Changeset
  import Ecto.Query
  alias Matara.{Files, Repo, Text}
  alias Matara.Files.File

  @limit 100
  @url_limit 2_048

  def validate(scope, floor_id, entries) when is_list(entries) and length(entries) <= @limit do
    result =
      entries
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, []}, fn {entry, index}, {:ok, attachments} ->
        case normalize(scope, floor_id, entry) do
          {:ok, attachment} ->
            {:cont, {:ok, [attachment | attachments]}}

          {:error, field, message} ->
            {:halt, invalid(message, path: "attachments[#{index}]#{field}")}
        end
      end)

    with {:ok, attachments} <- result, do: {:ok, Enum.reverse(attachments)}
  end

  def validate(_scope, _floor_id, _entries),
    do: invalid("must be an array of at most #{@limit} entries")

  def history_detail(floor_id, attachments) do
    digests = Enum.flat_map(attachments, &List.wrap(&1["file_sha256"]))

    files =
      if digests == [] do
        %{}
      else
        from(file in File, where: file.floor_id == ^floor_id and file.sha256 in ^digests)
        |> Repo.all()
        |> Map.new(&{&1.sha256, Map.take(&1, [:sha256, :size, :media_type])})
      end

    entries =
      Enum.map(attachments, fn
        %{"file_sha256" => digest, "label" => label} ->
          %{label: label, file: Map.fetch!(files, digest)}

        attachment ->
          attachment
      end)

    %{attachments: entries, attachment_count: length(entries)}
  end

  defp normalize(scope, floor_id, %{"label" => label} = entry) when is_binary(label) do
    with :ok <- validate_keys(entry),
         :ok <- validate_label(label),
         {:ok, target} <- normalize_target(scope, floor_id, entry["url"], entry["file_sha256"]) do
      {:ok, Map.put(target, "label", label)}
    end
  end

  defp normalize(_scope, _floor_id, %{"label" => nil}), do: {:error, ".label", "is required"}
  defp normalize(_scope, _floor_id, %{"label" => _}), do: {:error, ".label", "must be a string"}

  defp normalize(_scope, _floor_id, entry) when is_map(entry),
    do: {:error, ".label", "is required"}

  defp normalize(_scope, _floor_id, _entry), do: {:error, "", "must be an object"}

  defp validate_keys(entry) do
    case Enum.sort(Map.keys(entry) -- ~w(label url file_sha256)) do
      [] -> :ok
      _ -> {:error, "", "may contain only label, url and file_sha256"}
    end
  end

  defp validate_label(label) do
    case Text.errors(:label, label, :nonempty_string, 200) do
      [] ->
        :ok

      [{:label, {message, max: max}} | _] ->
        {:error, ".label", String.replace(message, "%{max}", to_string(max))}

      [{:label, message} | _] ->
        {:error, ".label", message}
    end
  end

  defp normalize_target(_scope, _floor_id, url, nil) when is_binary(url) do
    with [] <- Text.errors(:url, url, :string, @url_limit),
         false <- Regex.match?(~r/\s/u, url),
         {:ok, %URI{scheme: scheme, host: host}} <- URI.new(url),
         true <- scheme in ["http", "https"] and is_binary(host) and host != "" do
      {:ok, %{"url" => url}}
    else
      _ ->
        {:error, ".url", "must be a valid HTTP or HTTPS URL of at most #{@url_limit} characters"}
    end
  end

  defp normalize_target(scope, floor_id, nil, digest) when is_binary(digest) do
    if Files.file_attachable?(scope, floor_id, digest),
      do: {:ok, %{"file_sha256" => digest}},
      else: {:error, ".file_sha256", "must be the SHA-256 digest of a File you can attach"}
  end

  defp normalize_target(_scope, _floor_id, nil, nil),
    do: {:error, "", "must specify either url or file_sha256"}

  defp normalize_target(_scope, _floor_id, _url, nil),
    do: {:error, ".url", "must be a string"}

  defp normalize_target(_scope, _floor_id, nil, _digest),
    do: {:error, ".file_sha256", "must be a string"}

  defp normalize_target(_scope, _floor_id, _url, _digest),
    do: {:error, "", "must specify only one of url and file_sha256"}

  defp invalid(message, opts \\ []) do
    {:error, add_error(change({%{}, %{}}), :attachments, message, opts)}
  end
end
