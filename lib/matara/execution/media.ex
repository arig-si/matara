defmodule Matara.Execution.Media do
  @moduledoc "The images, videos, audio and 3D models Extensions generate for the agent of a Work Item."

  alias JSONRPC.Error
  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  @lookup_timeout_ms to_timeout(second: 30)
  @generate_timeout_ms to_timeout(minute: 10)
  @page_size 25

  @doc "A page of the Media Models of every Extension, taking one from each in turn, the best first."
  def list_models(request) do
    with {:ok, positions} <- positions(request[:cursor]) do
      params = Map.take(request, [:kind, :query])
      {pages, failures} = positions |> Enum.map(&page(&1, params)) |> Enum.split_with(&is_map/1)
      {models, positions} = take_in_turn(pages)

      answer =
        [
          errors: Enum.map(failures, fn {:error, {:failed, message}} -> message end),
          nextCursor: cursor(positions)
        ]
        |> Enum.reject(fn {_key, value} -> value in [nil, []] end)
        |> Map.new()

      {:ok, Map.put(answer, :models, models)}
    end
  end

  defp positions(nil), do: {:ok, Enum.map(Extensions.media_model_extensions(), &[&1, nil, 0])}

  defp positions(cursor) do
    with {:ok, json} <- Base.url_decode64(cursor, padding: false),
         {:ok, [_ | _] = positions} <- JSON.decode(json) do
      {:ok, positions}
    else
      _unreadable -> {:error, {:rule, "The cursor is not one list_media_models gave"}}
    end
  end

  defp cursor([]), do: nil
  defp cursor(positions), do: positions |> JSON.encode!() |> Base.url_encode64(padding: false)

  defp page([identifier, cursor, shown], params) do
    params = if cursor, do: Map.put(params, :cursor, cursor), else: params

    case Extensions.request(identifier, "mediaModel/list", params, @lookup_timeout_ms) do
      {:ok, %{"models" => models} = result} when is_list(models) ->
        models =
          for %{"name" => name, "kind" => kind, "description" => description} <- models do
            %{model: "#{identifier}/#{name}", kind: kind, description: description}
          end

        %{
          identifier: identifier,
          cursor: cursor,
          shown: shown,
          models: Enum.drop(models, shown),
          next_cursor: result["nextCursor"]
        }

      other ->
        failed(other, identifier)
    end
  end

  defp take_in_turn(pages) do
    for_result =
      for(
        {page, order} <- Enum.with_index(pages),
        {model, rank} <- Enum.with_index(page.models),
        do: {rank, order, model}
      )

    taken =
      for_result
      |> Enum.sort()
      |> Enum.take(@page_size)

    counts = Enum.frequencies_by(taken, fn {_rank, order, _model} -> order end)

    positions =
      for {page, order} <- Enum.with_index(pages),
          position = position(page, Map.get(counts, order, 0)),
          do: position

    {Enum.map(taken, fn {_rank, _order, model} -> model end), positions}
  end

  defp position(page, taken) do
    cond do
      taken < length(page.models) -> [page.identifier, page.cursor, page.shown + taken]
      page.next_cursor -> [page.identifier, page.next_cursor, 0]
      true -> nil
    end
  end

  def get_model(model) do
    with {:ok, identifier, name} <- find(model),
         do: get_model(identifier, name)
  end

  defp get_model(identifier, name) do
    case Extensions.request(identifier, "mediaModel/get", %{model: name}, @lookup_timeout_ms) do
      {:ok, %{"inputSchema" => %{} = input_schema, "returns" => returns}} ->
        {:ok, %{input_schema: input_schema, returns: returns}}

      other ->
        failed(other, identifier)
    end
  end

  def generate(work_item_id, %{model: model, input: input} = request) do
    with {:ok, identifier, name} <- find(model),
         {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      params = %{
        workbenchId: to_string(workbench.id),
        model: name,
        input: input,
        folder: request[:folder] || default_folder()
      }

      case Extensions.request(identifier, "media/generate", params, @generate_timeout_ms) do
        {:ok, %{"files" => files} = result} when is_list(files) ->
          files =
            for %{"path" => path, "mediaType" => media_type} <- files,
                do: %{path: path, media_type: media_type}

          {:ok, %{files: files, data: result["data"] || %{}}}

        other ->
          failed(other, identifier)
      end
    end
  end

  defp find(model) do
    with [identifier, name] <- String.split(model, "/", parts: 2),
         true <- identifier in Extensions.media_model_extensions() do
      {:ok, identifier, name}
    else
      _unknown -> {:error, {:rule, "No media model is named #{model}"}}
    end
  end

  defp default_folder,
    do: "generated/" <> Base.encode32(:crypto.strong_rand_bytes(5), case: :lower)

  defp failed({:ok, _result}, identifier),
    do: {:error, {:failed, "Extension #{identifier} gave an answer Matara cannot read"}}

  defp failed({:error, %Error{message: message}}, _identifier), do: {:error, {:failed, message}}

  defp failed({:error, :timeout}, identifier),
    do: {:error, {:failed, "Extension #{identifier} did not answer in time"}}

  defp failed({:error, :not_connected}, identifier),
    do: {:error, {:failed, "Extension #{identifier} is unavailable"}}

  defp failed({:error, :too_large}, _identifier),
    do: {:error, {:failed, "The input is too large"}}
end
