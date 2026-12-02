defmodule MataraWeb.CustomerMcp.InputResponses do
  @moduledoc false

  # The Tasks v2 InputResponse union covers elicitation, roots and sampling.
  # Waits request none of these. Validate before ignoring unrecognized keys.
  def valid?(responses) when is_map(responses),
    do: Enum.all?(responses, fn {_key, value} -> response?(value) end)

  def valid?(_responses), do: false

  def icons?(icons), do: array?(icons, &icon?/1)

  defp response?(response) when is_map(response),
    do: elicitation?(response) or roots?(response) or sampling?(response)

  defp response?(_response), do: false

  defp elicitation?(%{"action" => action} = response) when action in ~w(accept cancel decline),
    do: optional?(response, "content", &elicitation_content?/1)

  defp elicitation?(_response), do: false

  defp elicitation_content?(content) when is_map(content),
    do: Enum.all?(content, fn {_key, value} -> form_value?(value) end)

  defp elicitation_content?(_content), do: false

  defp form_value?(value) when is_binary(value) or is_boolean(value), do: true
  defp form_value?(value) when is_list(value), do: Enum.all?(value, &is_binary/1)
  defp form_value?(value), do: integer?(value)

  defp roots?(%{"roots" => roots}), do: array?(roots, &root?/1)
  defp roots?(_response), do: false

  defp root?(%{"uri" => uri} = root) when is_binary(uri),
    do: strings?(root, ~w(name)) and optional?(root, "_meta", &is_map/1)

  defp root?(_root), do: false

  defp sampling?(%{"content" => content, "role" => role, "model" => model} = response)
       when role in ~w(user assistant) and is_binary(model) do
    (sampling_block?(content) or array?(content, &sampling_block?/1)) and
      strings?(response, ~w(stopReason)) and optional?(response, "_meta", &is_map/1)
  end

  defp sampling?(_response), do: false

  defp sampling_block?(
         %{"type" => "tool_use", "id" => id, "name" => name, "input" => input} = block
       )
       when is_binary(id) and is_binary(name) and is_map(input),
       do: optional?(block, "_meta", &is_map/1)

  defp sampling_block?(%{"type" => "tool_result", "toolUseId" => id, "content" => list} = block)
       when is_binary(id) do
    array?(list, &content_block?/1) and optional?(block, "isError", &is_boolean/1) and
      optional?(block, "_meta", &is_map/1)
  end

  defp sampling_block?(%{"type" => type} = block) when type in ~w(text image audio),
    do: content_block?(block)

  defp sampling_block?(_block), do: false

  defp content_block?(%{"type" => "text", "text" => text} = block) when is_binary(text),
    do: common_content?(block)

  defp content_block?(%{"type" => type, "data" => data, "mimeType" => mime} = block)
       when type in ~w(image audio) and is_binary(data) and is_binary(mime),
       do: common_content?(block)

  defp content_block?(%{"type" => "resource_link", "uri" => uri, "name" => name} = block)
       when is_binary(uri) and is_binary(name) do
    strings?(block, ~w(description mimeType title)) and optional?(block, "icons", &icons?/1) and
      optional?(block, "size", &integer?/1) and common_content?(block)
  end

  defp content_block?(%{"type" => "resource", "resource" => %{"uri" => uri} = resource} = block)
       when is_binary(uri) do
    (is_binary(resource["text"]) or is_binary(resource["blob"])) and
      strings?(resource, ~w(mimeType)) and optional?(resource, "_meta", &is_map/1) and
      common_content?(block)
  end

  defp content_block?(_block), do: false

  defp common_content?(block) do
    optional?(block, "_meta", &is_map/1) and optional?(block, "annotations", &annotations?/1)
  end

  defp annotations?(annotations) when is_map(annotations) do
    optional?(annotations, "audience", &array?(&1, fn role -> role in ~w(user assistant) end)) and
      optional?(annotations, "priority", &priority?/1) and strings?(annotations, ~w(lastModified))
  end

  defp annotations?(_annotations), do: false

  defp icon?(%{"src" => src} = icon) when is_binary(src) do
    strings?(icon, ~w(mimeType)) and optional?(icon, "theme", &(&1 in ~w(dark light))) and
      optional?(icon, "sizes", &array?(&1, fn size -> is_binary(size) end))
  end

  defp icon?(_icon), do: false

  defp priority?({:json_decimal, token}) do
    case Decimal.parse(token) do
      {%Decimal{} = value, ""} ->
        Decimal.compare(value, 0) != :lt and Decimal.compare(value, 1) != :gt

      _ ->
        false
    end
  end

  defp priority?(value), do: value in [0, 1]

  defp integer?({:json_decimal, token}) do
    case Decimal.parse(token) do
      {%Decimal{} = value, ""} -> Decimal.integer?(value)
      _ -> false
    end
  end

  defp integer?(value), do: is_integer(value)

  defp strings?(object, fields),
    do: Enum.all?(fields, &optional?(object, &1, fn v -> is_binary(v) end))

  defp optional?(object, key, predicate) do
    case Map.fetch(object, key) do
      {:ok, value} -> predicate.(value)
      :error -> true
    end
  end

  defp array?(array, predicate) when is_list(array), do: Enum.all?(array, predicate)
  defp array?(_array, _predicate), do: false
end
