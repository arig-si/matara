defmodule ACP.SessionSettingsTest do
  use ExUnit.Case, async: true

  alias ACP.SessionSettings

  defp config_option(category, current_value, values) do
    %{
      "type" => "select",
      "id" => "adapter-" <> category,
      "category" => category,
      "currentValue" => current_value,
      "options" => Enum.map(values, &%{"value" => &1})
    }
  end

  test "new session requests include metadata and fall back when the agent lacks system prompt support" do
    settings = %SessionSettings{system_prompt: "Record audio", meta: %{example: true}}
    session_capabilities = %{"systemPrompt" => %{}}

    assert {%{
              _meta: %{example: true},
              systemPrompt: %{mode: "append", content: [%{text: "Record audio"}]}
            }, nil} =
             SessionSettings.new_session_request(settings, session_capabilities, %{})

    assert {%{_meta: %{example: true}}, "Record audio"} =
             SessionSettings.new_session_request(settings, %{}, %{})
  end

  test "selection by id is independent of the advertised category" do
    option = config_option("quality", "high", ["high"])
    settings = %SessionSettings{config_selections: [{{"id", "adapter-quality"}, "high"}]}

    assert :ok =
             SessionSettings.apply_config_options(settings, [option], fn _, _ ->
               flunk()
             end)
  end

  test "the next setting uses the options returned after the model changed" do
    settings = %SessionSettings{
      config_selections: [
        {{"category", "model"}, "audio"},
        {{"category", "thought_level"}, "high"}
      ]
    }

    initial = config_option("model", "default", ["audio"])
    model = config_option("model", "audio", ["audio"])
    thought_level = config_option("thought_level", "low", ["low", "high"])

    set_config_option = fn
      "adapter-model", "audio" ->
        {:ok, %{"configOptions" => [model, thought_level]}, "", nil}

      "adapter-thought_level", "high" ->
        {:ok, %{"configOptions" => [model, %{thought_level | "currentValue" => "high"}]}, "", nil}
    end

    assert :ok = SessionSettings.apply_config_options(settings, [initial], set_config_option)
  end

  test "refuse missing options and false confirmations" do
    settings = %SessionSettings{config_selections: [{{"category", "model"}, "audio"}]}

    for options <- [nil, [], [config_option("model", "default", ["other"])]] do
      assert {:unsupported, _} =
               SessionSettings.apply_config_options(settings, options, fn _, _ ->
                 flunk("unsupported value")
               end)
    end

    set_session_config_option_response = %{
      "configOptions" => [config_option("model", "default", ["audio"])]
    }

    assert {:unsupported, _} =
             SessionSettings.apply_config_options(
               settings,
               set_session_config_option_response["configOptions"],
               fn _, _ -> {:ok, set_session_config_option_response, "", nil} end
             )
  end
end
