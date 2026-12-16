defmodule ACP.SessionSettings do
  @moduledoc "The settings that a Harness must confirm before its first Turn."

  defstruct [:title, :instructions, :metadata, selections: []]

  def prepare(%__MODULE__{} = settings, hello, params) do
    params = if settings.metadata, do: Map.put(params, :_meta, settings.metadata), else: params
    capability = get_in(hello, ["agentCapabilities", "sessionCapabilities", "systemPrompt"])

    case settings.instructions do
      text when is_map(capability) and text not in [nil, ""] ->
        prompt = %{mode: "append", content: [%{type: "text", text: text}]}
        {Map.put(params, :systemPrompt, prompt), nil}

      text ->
        {params, text}
    end
  end

  def configure(%__MODULE__{selections: selections}, response, set) do
    configure_options(selections, response["configOptions"], set, [])
  end

  defp configure_options([], _, _, _), do: :ok

  defp configure_options([{selector, value} = choice | rest], options, set, applied) do
    with %{"id" => id, "type" => "select"} = option when is_binary(id) <- find(options, selector),
         {:ok, updated} <- select(option, value, options, set),
         true <-
           Enum.all?([choice | applied], fn {k, v} ->
             match?(%{"currentValue" => ^v}, find(updated, k))
           end) do
      configure_options(rest, updated, set, [choice | applied])
    else
      {:error, problem} when problem in [:timeout, :invalid_response] ->
        {:error, problem}

      {:error, {:exit, _}} = error ->
        error

      _ ->
        {_, key} = selector
        {:unsupported, "Harness could not confirm the requested #{key} setting"}
    end
  end

  defp find(options, {field, key}) when is_list(options) do
    case Enum.filter(options, &match?(%{^field => ^key}, &1)) do
      [option] -> option
      _ -> nil
    end
  end

  defp find(_, _), do: nil

  defp select(%{"currentValue" => value}, value, options, _), do: {:ok, options}

  defp select(%{"id" => id, "options" => choices}, value, _, set) do
    with true <- offered?(choices, value),
         {:ok, %{"configOptions" => updated}, _, _} <- set.(id, value) do
      {:ok, updated}
    end
  end

  defp select(_, _, _, _), do: :unsupported

  defp offered?(choices, value) when is_list(choices) do
    Enum.any?(choices, fn
      %{"value" => ^value} -> true
      %{"options" => group} -> offered?(group, value)
      _ -> false
    end)
  end

  defp offered?(_, _), do: false
end
