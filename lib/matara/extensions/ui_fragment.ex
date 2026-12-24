defmodule Matara.Extensions.UiFragment do
  @moduledoc "The markup an Extension answers to show something in Matara's UI, checked against what Matara draws."

  @max_bytes 65_536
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
    with :ok <- check_bytes(fragment), do: read(fragment, identifier)
  end

  defp check_bytes(fragment) do
    cond do
      byte_size(fragment) > @max_bytes -> {:error, :too_large}
      not String.valid?(fragment) or String.contains?(fragment, <<0>>) -> {:error, :not_utf8}
      String.contains?(fragment, ["<!DOCTYPE", "<!ENTITY"]) -> {:error, :doctype}
      true -> :ok
    end
  end

  defp read(fragment, identifier) do
    options = [
      :disallow_entities,
      external_entities: :none,
      event_fun: fn event, _location, state -> event(event, state, identifier) end,
      event_state: {[], nil}
    ]

    case :xmerl_sax_parser.stream(fragment, options) do
      {:ok, {[], {_tag, _props, _children} = root}, rest} -> trailing(root, rest)
      {:refused, _location, reason, _end_tags, _state} -> {:error, reason}
      _error -> {:error, :not_well_formed}
    end
  catch
    :error, _reason -> {:error, :not_well_formed}
  end

  defp trailing(root, rest) do
    if rest =~ ~r/\A[ \t\r\n]*\z/, do: {:ok, root}, else: {:error, :not_well_formed}
  end

  defp event({:startElement, uri, name, {prefix, _local}, attributes}, {open, root}, identifier) do
    if length(open) >= @max_depth, do: refuse(:too_deep)
    if uri != [] or prefix != [], do: refuse(:unknown_tag)

    tag = List.to_string(name)
    spec = Map.get(@tags, tag) || refuse(:unknown_tag)
    check_place(tag, open)

    {[{tag, props(spec, attributes, identifier), []} | open], root}
  end

  defp event(
         {:endElement, _uri, _name, _qualified},
         {[{tag, props, children} | open], root},
         _identifier
       ) do
    node = {tag, props, Enum.reverse(children)}

    case open do
      [] ->
        {[], node}

      [{parent, parent_props, siblings} | rest] ->
        {[{parent, parent_props, [node | siblings]} | rest], root}
    end
  end

  defp event({kind, characters}, {[{tag, props, children} | open], root}, _identifier)
       when kind in [:characters, :ignorableWhitespace] do
    text = List.to_string(characters)

    cond do
      @tags[tag].holds == :text -> {[{tag, props, append(children, text)} | open], root}
      String.trim(text) == "" -> {[{tag, props, children} | open], root}
      true -> refuse(:unexpected_text)
    end
  end

  defp event({:processingInstruction, _target, _data}, _state, _identifier),
    do: refuse(:processing_instruction)

  defp event({:startPrefixMapping, _prefix, _uri}, _state, _identifier),
    do: refuse(:unknown_attribute)

  defp event(_event, state, _identifier), do: state

  defp append([previous | children], text), do: [previous <> text | children]
  defp append([], text), do: [text]

  defp check_place("fact", [{"facts", _props, _children} | _open]), do: :ok
  defp check_place("fact", _open), do: refuse(:unexpected_tag)
  defp check_place(_tag, []), do: :ok

  defp check_place(_tag, [{parent, _props, _children} | _open]) do
    if @tags[parent].holds != :tags, do: refuse(:unexpected_tag)
  end

  defp props(spec, attributes, identifier) do
    props =
      Map.new(attributes, fn {uri, prefix, name, value} ->
        if uri != [] or prefix != [], do: refuse(:unknown_attribute)

        name = List.to_string(name)
        allowed = Map.get(spec.attributes, name) || refuse(:unknown_attribute)

        {name, value(allowed, List.to_string(value), identifier)}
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
