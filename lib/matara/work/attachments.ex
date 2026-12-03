defmodule Matara.Work.Attachments do
  @moduledoc false

  import Ecto.Changeset
  import Ecto.Query
  alias Matara.{Files, Floors, Text}
  alias Matara.Accounts.Scope
  alias Matara.Floors.Revision
  alias Matara.History.Event
  alias Matara.Work.{Access, Order}

  @limit 100
  @url_limit 2_048

  def validate(scope, floor_id, entries) do
    validate_entries(entries, &file_attachable?(scope, floor_id, &1))
  end

  @doc """
  Whether the scope can attach the File of the Floor with the digest.

  A runner can attach what it can read. Anyone else can attach any File of the Floor.
  """
  def file_attachable?(%Scope{kind: :runner} = scope, floor_id, sha256),
    do: Floors.file_readable?(scope, floor_id, sha256)

  def file_attachable?(_scope, floor_id, sha256),
    do: Files.file_exists?(Scope.system(), floor_id, sha256) == true

  @doc """
  Query of the Work Items the scope can access, joined to `:file` by its attachments.

  Select `1` for each File, named `:file`, attached to an accessible Work Item of its Floor.
  """
  def attached_files(scope) do
    # Read the attempt's attachments from History after the current return is cleared.
    returned =
      from event in Event,
        where:
          event.order_id == parent_as(:item).order_id and event.item_id == parent_as(:item).id and
            event.kind == "returned",
        where:
          fragment(
            "? -> 'attachments' @> jsonb_build_array(jsonb_build_object('file', jsonb_build_object('sha256', ?)))",
            event.detail,
            parent_as(:file).sha256
          ),
        select: 1

    from item in Access.items(scope),
      as: :item,
      join: order in Order,
      on: item.order_id == order.id,
      join: revision in Revision,
      on: order.revision_id == revision.id,
      where: revision.floor_id == parent_as(:file).floor_id,
      where:
        fragment(
          "to_jsonb(? || ?) @> jsonb_build_array(jsonb_build_object('file_sha256', ?))",
          item.attachments,
          item.returned_attachments,
          parent_as(:file).sha256
        ) or exists(subquery(returned)),
      select: 1
  end

  def validate_input(entries) do
    with {:ok, _attachments} <- validate_entries(entries, &Files.digest?/1), do: :ok
  end

  defp validate_entries(entries, attachable?)
       when is_list(entries) and length(entries) <= @limit do
    result =
      entries
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, []}, fn {entry, index}, {:ok, attachments} ->
        case normalize(entry, attachable?) do
          {:ok, attachment} ->
            {:cont, {:ok, [attachment | attachments]}}

          {:error, field, message} ->
            {:halt, invalid(message, path: "attachments[#{index}]#{field}")}
        end
      end)

    with {:ok, attachments} <- result, do: {:ok, Enum.reverse(attachments)}
  end

  defp validate_entries(_entries, _attachable?),
    do: invalid("must be an array of at most #{@limit} entries")

  def history_detail(floor_id, attachments) do
    digests = Enum.flat_map(attachments, &List.wrap(&1["file_sha256"]))

    files =
      if digests == [] do
        %{}
      else
        {:ok, files} = Files.file_metadata_by_digest(Scope.system(), floor_id, digests)
        files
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

  defp normalize(%{"label" => label} = entry, attachable?) when is_binary(label) do
    with :ok <- validate_keys(entry),
         :ok <- validate_label(label),
         {:ok, target} <- normalize_target(entry["url"], entry["file_sha256"], attachable?) do
      {:ok, Map.put(target, "label", label)}
    end
  end

  defp normalize(%{"label" => nil}, _attachable?), do: {:error, ".label", "is required"}
  defp normalize(%{"label" => _}, _attachable?), do: {:error, ".label", "must be a string"}

  defp normalize(entry, _attachable?) when is_map(entry),
    do: {:error, ".label", "is required"}

  defp normalize(_entry, _attachable?), do: {:error, "", "must be an object"}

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

  defp normalize_target(url, nil, _attachable?) when is_binary(url) do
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

  defp normalize_target(nil, digest, attachable?) when is_binary(digest) do
    if attachable?.(digest),
      do: {:ok, %{"file_sha256" => digest}},
      else: {:error, ".file_sha256", "must be the SHA-256 digest of a File you can attach"}
  end

  defp normalize_target(nil, nil, _attachable?),
    do: {:error, "", "must specify either url or file_sha256"}

  defp normalize_target(_url, nil, _attachable?),
    do: {:error, ".url", "must be a string"}

  defp normalize_target(nil, _digest, _attachable?),
    do: {:error, ".file_sha256", "must be a string"}

  defp normalize_target(_url, _digest, _attachable?),
    do: {:error, "", "must specify only one of url and file_sha256"}

  defp invalid(message, opts \\ []) do
    {:error, add_error(change({%{}, %{}}), :attachments, message, opts)}
  end
end
