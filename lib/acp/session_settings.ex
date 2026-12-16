defmodule ACP.SessionSettings do
  @moduledoc "Client preferences for session creation and configuration."

  defstruct [:title, :system_prompt, :meta, config_selections: []]

  def new_session_request(%__MODULE__{} = settings, session_capabilities, params) do
    params = if settings.meta, do: Map.put(params, :_meta, settings.meta), else: params

    case {session_capabilities["systemPrompt"], settings.system_prompt} do
      {system_prompt_capabilities, text}
      when is_map(system_prompt_capabilities) and text not in [nil, ""] ->
        system_prompt = %{mode: "append", content: [%{type: "text", text: text}]}
        {Map.put(params, :systemPrompt, system_prompt), nil}

      {_, text} ->
        {params, text}
    end
  end

  def apply_config_options(%__MODULE__{} = settings, config_options, set_config_option) do
    apply_selections(settings.config_selections, config_options, set_config_option, [])
  end

  defp apply_selections([], _, _, _), do: :ok

  defp apply_selections(
         [{selector, value} = selection | remaining],
         config_options,
         set_config_option,
         applied
       ) do
    with %{"id" => config_id, "type" => "select"} = config_option when is_binary(config_id) <-
           find_config_option(config_options, selector),
         {:ok, updated_options} <-
           select_value(config_option, value, config_options, set_config_option),
         true <- Enum.all?([selection | applied], &confirmed?(updated_options, &1)) do
      apply_selections(remaining, updated_options, set_config_option, [selection | applied])
    else
      {:error, reason} when reason in [:timeout, :invalid_response] ->
        {:error, reason}

      {:error, {:exit, _}} = error ->
        error

      _ ->
        {_, id_or_category} = selector
        {:unsupported, "Agent could not confirm the requested #{id_or_category} config option"}
    end
  end

  defp confirmed?(config_options, {selector, value}) do
    match?(%{"currentValue" => ^value}, find_config_option(config_options, selector))
  end

  defp find_config_option(config_options, {field, id_or_category}) when is_list(config_options) do
    case Enum.filter(config_options, &match?(%{^field => ^id_or_category}, &1)) do
      [config_option] -> config_option
      _ -> nil
    end
  end

  defp find_config_option(_, _), do: nil

  defp select_value(%{"currentValue" => value}, value, config_options, _),
    do: {:ok, config_options}

  defp select_value(
         %{"id" => config_id, "options" => select_options},
         value,
         _,
         set_config_option
       ) do
    with true <- offered?(select_options, value),
         {:ok, %{"configOptions" => updated_options}, _, _} <-
           set_config_option.(config_id, value) do
      {:ok, updated_options}
    end
  end

  defp select_value(_, _, _, _), do: :unsupported

  defp offered?(select_options, value) when is_list(select_options) do
    Enum.any?(select_options, fn
      %{"value" => ^value} -> true
      %{"options" => group_options} -> offered?(group_options, value)
      _ -> false
    end)
  end

  defp offered?(_, _), do: false
end
