defmodule Matara.Floors.HarnessSettings do
  @moduledoc false

  @claude_modes ~w(default acceptEdits plan auto bypassPermissions)
  @codex_modes ~w(agent-full-access agent read-only workspace-write permission-profile:container)
  @approval_modes ~w(auto writes prompt approve)

  def errors(harness, settings) when harness in ["claude_code", "claude-code"] do
    validate(settings, %{
      "mode" => choice(@claude_modes),
      "subagents" => type(&is_boolean/1, "must be a boolean"),
      "settings_json" => &claude_settings/1
    })
  end

  def errors("codex", settings) do
    validate(settings, %{
      "mode" => choice(@codex_modes),
      "fast" => type(&is_boolean/1, "must be a boolean"),
      "mcp_servers" => named_entries(&server/2)
    })
  end

  def errors("remote-acp", settings), do: validate(settings, %{})
  def errors(_harness, _settings), do: []

  defp claude_settings(settings) when is_map(settings) do
    api_key =
      if Map.has_key?(settings, "apiKeyHelper"),
        do: [{"apiKeyHelper", "is configured by the runner"}],
        else: []

    env = Map.get(settings, "env")

    if is_map(env) do
      api_key ++
        for key <- Enum.sort(Map.keys(env)),
            key == "CLAUDE_CONFIG_DIR" or String.starts_with?(key, "ANTHROPIC_"),
            do: {"env.#{key}", "is configured by the runner"}
    else
      api_key
    end
  end

  defp claude_settings(_settings), do: [{"", "must be an object"}]

  defp server(name, settings) when is_map(settings) do
    approval_fields = %{
      "default_tools_approval_mode" => choice(@approval_modes),
      "tools" => named_entries(&tool/2)
    }

    if name == "matara" do
      validate(settings, approval_fields)
    else
      transport_fields = %{
        "url" => type(&http_url?/1, "must be an HTTP(S) URL"),
        "command" => type(&nonempty_string?/1, "must be a nonempty string"),
        "args" => type(&string_list?/1, "must be an array of strings")
      }

      errors = validate(settings, Map.merge(transport_fields, approval_fields))

      case {Map.has_key?(settings, "url"), Map.has_key?(settings, "command"),
            Map.has_key?(settings, "args")} do
        {true, false, false} -> errors
        {false, true, _} -> errors
        _ -> errors ++ [{"", "requires either url or command with optional args"}]
      end
    end
  end

  defp server(_name, _settings), do: [{"", "must be an object"}]

  defp tool(_name, settings) when is_map(settings) do
    fields = %{"approval_mode" => choice(@approval_modes)}

    if Map.has_key?(settings, "approval_mode"),
      do: validate(settings, fields),
      else: [{"approval_mode", "is required"} | validate(settings, fields)]
  end

  defp tool(_name, _settings), do: [{"", "must be an object"}]

  defp validate(settings, fields) do
    Enum.flat_map(Enum.sort(settings), fn {key, value} ->
      errors =
        case Map.fetch(fields, key) do
          {:ok, validator} -> validator.(value)
          :error -> [{"", "is not a supported setting"}]
        end

      prefix(errors, key)
    end)
  end

  defp named_entries(validator) do
    fn
      entries when is_map(entries) ->
        Enum.flat_map(Enum.sort(entries), fn
          {"", _} -> [{"", "must have nonempty names"}]
          {key, value} -> prefix(validator.(key, value), key)
        end)

      _ ->
        [{"", "must be an object"}]
    end
  end

  defp prefix(errors, key) do
    Enum.map(errors, fn
      {"", message} -> {key, message}
      {field, message} -> {"#{key}.#{field}", message}
    end)
  end

  defp choice(values), do: type(&(&1 in values), "must be one of #{Enum.join(values, ", ")}")

  defp type(valid?, message) do
    fn value -> if valid?.(value), do: [], else: [{"", message}] end
  end

  defp nonempty_string?(value), do: is_binary(value) and String.trim(value) != ""
  defp string_list?(value), do: is_list(value) and Enum.all?(value, &is_binary/1)

  defp http_url?(value) when is_binary(value) do
    case URI.new(value) do
      {:ok, %URI{scheme: scheme, host: host}} ->
        scheme in ["http", "https"] and nonempty_string?(host)

      _ ->
        false
    end
  end

  defp http_url?(_value), do: false
end
