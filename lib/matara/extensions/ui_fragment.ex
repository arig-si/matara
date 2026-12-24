defmodule Matara.Extensions.UiFragment do
  @moduledoc "The markup an Extension answers to show something in Matara's UI, checked against what Matara draws."

  alias Matara.Extensions.Extension

  @max_bytes 65_536
  @declared_encoding ~r/\A(?:\x{FEFF})?<\?xml[ \t\r\n][^>]*?[ \t\r\n]encoding[ \t\r\n]*=[ \t\r\n]*["']([^"']*)/u
  @max_depth 8
  @tags %{
    "stack" => %{attributes: %{}, required: [], holds: :tags},
    "text" => %{attributes: %{"tone" => ["default", "muted"]}, required: [], holds: :text},
    "badge" => %{
      attributes: %{"tone" => ["neutral", "success", "warning", "danger"]},
      required: [],
      holds: :text
    },
    "facts" => %{attributes: %{}, required: [], holds: :facts},
    "fact" => %{attributes: %{"label" => :any}, required: ["label"], holds: :text},
    "button-link" => %{attributes: %{"href" => :path}, required: ["href"], holds: :text}
  }

  def parse(fragment, identifier) do
    with :ok <- check_identifier(identifier),
         :ok <- check_bytes(fragment),
         {:ok, root} <- read(fragment) do
      {:ok, check(root, :tags, identifier)}
    end
  catch
    {:refused, reason} -> {:error, reason}
  end

  defp check_identifier(identifier) do
    if Extension.identifier?(identifier), do: :ok, else: {:error, :invalid_identifier}
  end

  defp check_bytes(fragment) do
    cond do
      byte_size(fragment) > @max_bytes -> {:error, :too_large}
      not String.valid?(fragment) or String.contains?(fragment, <<0>>) -> {:error, :not_utf8}
      declares_another_encoding?(fragment) -> {:error, :not_utf8}
      String.contains?(fragment, ["<!DOCTYPE", "<!ENTITY"]) -> {:error, :doctype}
      true -> :ok
    end
  end

  defp declares_another_encoding?(fragment) do
    case Regex.run(@declared_encoding, fragment) do
      [_declaration, encoding] -> String.downcase(encoding) != "utf-8"
      nil -> false
    end
  end

  defp read(fragment) do
    options = [
      :disallow_entities,
      external_entities: :none,
      event_fun: fn event, _location, state -> read_event(event, state) end,
      event_state: {[], nil}
    ]

    case :xmerl_sax_parser.stream(fragment, options) do
      {:ok, {[], {_tag, _attributes, _children} = root}, rest} -> trailing(root, rest)
      {:refused, _location, reason, _end_tags, _state} -> {:error, reason}
      _error -> {:error, :not_well_formed}
    end
  catch
    :error, _reason -> {:error, :not_well_formed}
  end

  defp trailing(root, rest) do
    if rest =~ ~r/\A[ \t\r\n]*\z/, do: {:ok, root}, else: {:error, :not_well_formed}
  end

  defp read_event({:startElement, _uri, _local, name, attributes}, {open, root}) do
    if length(open) >= @max_depth, do: refuse(:too_deep)

    attributes =
      for {_uri, prefix, local, value} <- attributes,
          do: {qualified({prefix, local}), List.to_string(value)}

    {[{qualified(name), attributes, []} | open], root}
  end

  defp read_event(
         {:endElement, _uri, _local, _name},
         {[{tag, attributes, children} | open], root}
       ) do
    element = {tag, attributes, Enum.reverse(children)}

    case open do
      [] ->
        {[], element}

      [{parent, parent_attributes, siblings} | rest] ->
        {[{parent, parent_attributes, [element | siblings]} | rest], root}
    end
  end

  defp read_event({kind, characters}, {[{tag, attributes, children} | open], root})
       when kind in [:characters, :ignorableWhitespace],
       do: {[{tag, attributes, append(children, List.to_string(characters))} | open], root}

  defp read_event({:processingInstruction, _target, _data}, _state),
    do: refuse(:processing_instruction)

  defp read_event({:startPrefixMapping, _prefix, _uri}, _state), do: refuse(:unknown_attribute)
  defp read_event(_event, state), do: state

  defp qualified({[], local}), do: List.to_string(local)
  defp qualified({prefix, local}), do: "#{prefix}:#{local}"

  defp append([previous | children], text) when is_binary(previous),
    do: [previous <> text | children]

  defp append(children, text), do: [text | children]

  defp check({tag, attributes, children}, parent_holds, identifier) do
    spec = Map.get(@tags, tag) || refuse(:unknown_tag)

    if tag == "fact" != (parent_holds == :facts), do: refuse(:unexpected_tag)

    {tag, props(spec, attributes, identifier), children(spec.holds, children, identifier)}
  end

  defp children(:text, children, _identifier) do
    if Enum.all?(children, &is_binary/1), do: children, else: refuse(:unexpected_tag)
  end

  defp children(holds, children, identifier) do
    Enum.flat_map(children, fn
      text when is_binary(text) ->
        if String.trim(text) == "", do: [], else: refuse(:unexpected_text)

      element ->
        [check(element, holds, identifier)]
    end)
  end

  defp props(spec, attributes, identifier) do
    props =
      Map.new(attributes, fn {name, value} ->
        allowed = Map.get(spec.attributes, name) || refuse(:unknown_attribute)
        {name, value(allowed, value, identifier)}
      end)

    if Enum.all?(spec.required, &is_map_key(props, &1)),
      do: props,
      else: refuse(:missing_attribute)
  end

  defp value(:any, value, _identifier), do: value
  defp value(:path, href, identifier), do: extension_path(href, identifier)

  defp value(allowed, value, _identifier) do
    if value in allowed, do: value, else: refuse(:invalid_value)
  end

  defp extension_path(href, identifier) do
    with true <- String.starts_with?(href, "/") and not String.starts_with?(href, "//"),
         false <- href =~ ~r/[\\\x00-\x20\x7f]|%(?![0-9A-Fa-f]{2})/,
         {:ok, %URI{scheme: nil, host: nil, path: path}} <- URI.new(href),
         false <- path |> String.split("/") |> Enum.any?(&leaves_prefix?/1) do
      "/ext/" <> identifier <> href
    else
      _refused -> refuse(:invalid_href)
    end
  end

  defp leaves_prefix?(segment) do
    decoded = URI.decode(segment)
    decoded in [".", ".."] or String.contains?(decoded, ["/", "\\"])
  end

  defp refuse(reason), do: throw({:refused, reason})
end
