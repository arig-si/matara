defmodule ACP.SessionSettingsTest do
  use ExUnit.Case, async: true

  alias ACP.SessionSettings

  defp select(category, current, allowed) do
    %{
      "type" => "select",
      "id" => "adapter-" <> category,
      "category" => category,
      "currentValue" => current,
      "options" => Enum.map(allowed, &%{"value" => &1})
    }
  end

  test "metadata accompanies the session and unsupported instructions fall back to the caller" do
    config = %SessionSettings{instructions: "Record audio", metadata: %{example: true}}
    hello = %{"agentCapabilities" => %{"sessionCapabilities" => %{"systemPrompt" => %{}}}}

    assert {%{
              _meta: %{example: true},
              systemPrompt: %{mode: "append", content: [%{text: "Record audio"}]}
            }, nil} =
             SessionSettings.prepare(config, hello, %{})

    assert {%{_meta: %{example: true}}, "Record audio"} =
             SessionSettings.prepare(config, %{}, %{})
  end

  test "selection by id is independent of the advertised category" do
    option = select("quality", "high", ["high"])
    config = %SessionSettings{selections: [{{"id", "adapter-quality"}, "high"}]}

    assert :ok =
             SessionSettings.configure(config, %{"configOptions" => [option]}, fn _, _ ->
               flunk()
             end)
  end

  test "the next setting uses the options returned after the model changed" do
    config = %SessionSettings{
      selections: [{{"category", "model"}, "audio"}, {{"category", "thought_level"}, "high"}]
    }

    initial = select("model", "default", ["audio"])
    model = select("model", "audio", ["audio"])
    effort = select("thought_level", "low", ["low", "high"])

    set = fn
      "adapter-model", "audio" ->
        {:ok, %{"configOptions" => [model, effort]}, "", nil}

      "adapter-thought_level", "high" ->
        {:ok, %{"configOptions" => [model, %{effort | "currentValue" => "high"}]}, "", nil}
    end

    assert :ok = SessionSettings.configure(config, %{"configOptions" => [initial]}, set)
  end

  test "refuse missing options and false confirmations" do
    config = %SessionSettings{selections: [{{"category", "model"}, "audio"}]}

    for options <- [nil, [], [select("model", "default", ["other"])]] do
      assert {:unsupported, _} =
               SessionSettings.configure(config, %{"configOptions" => options}, fn _, _ ->
                 flunk("unsupported value")
               end)
    end

    response = %{"configOptions" => [select("model", "default", ["audio"])]}

    assert {:unsupported, _} =
             SessionSettings.configure(config, response, fn _, _ -> {:ok, response, "", nil} end)
  end
end
