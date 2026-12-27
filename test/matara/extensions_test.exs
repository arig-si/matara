defmodule Matara.ExtensionsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Extension

  @identifier "com.example.tickets"
  @url "wss://tickets.example:4000/matara"
  @attrs %{"title" => "Tickets", "websocket_url" => @url}

  setup do
    %{owner: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  describe "register/3" do
    test "with an invalid identifier returns an error", %{owner: owner} do
      for identifier <- [
            "single",
            "Example.test",
            "foo.-bar",
            "foo.bar-",
            "foo..bar",
            String.duplicate("a", 64) <> ".test",
            Enum.join(List.duplicate(String.duplicate("a", 63), 4), ".")
          ] do
        assert {:error, changeset} =
                 Extensions.register(owner, identifier, @attrs)

        assert %{identifier: [_]} = errors_on(changeset)
      end
    end

    test "with an invalid websocket_url returns an error", %{owner: owner} do
      for url <- [
            nil,
            "",
            "wss://",
            "ws:///matara",
            "https://tickets.example",
            "tickets.example",
            "ws://tickets.example:0",
            "ws://tickets.example:65536",
            "ws://tickets.example/a b"
          ] do
        assert {:error, changeset} =
                 Extensions.register(owner, @identifier, %{@attrs | "websocket_url" => url})

        assert %{websocket_url: ["must be a ws:// or wss:// URL with a host"]} =
                 errors_on(changeset)
      end
    end

    test "without a websocket_url returns an error", %{owner: owner} do
      assert {:error, changeset} = Extensions.register(owner, @identifier, %{})

      assert %{websocket_url: ["must be a ws:// or wss:// URL with a host"]} =
               errors_on(changeset)
    end

    test "without a title returns an error", %{owner: owner} do
      for attrs <- [%{"websocket_url" => @url}, %{@attrs | "title" => " "}] do
        assert {:error, changeset} = Extensions.register(owner, @identifier, attrs)
        assert %{title: ["can't be blank"]} = errors_on(changeset)
      end
    end

    test "replaces the title on each registration", %{owner: owner} do
      {:ok, _first} = Extensions.register(owner, @identifier, @attrs)
      {:ok, _second} = Extensions.register(owner, @identifier, %{@attrs | "title" => "Desk"})
      assert %{title: "Desk"} = Extensions.get_extension!(owner, @identifier)
    end

    test "makes the short name from the title", %{owner: owner} do
      for {title, short_name} <- [
            {"Grok", "grok"},
            {"TypeSafe AI", "typesafe_ai"},
            {"Café 24/7", "caf__24_7"},
            {String.duplicate("Long ", 10), String.duplicate("long_", 6) <> "lo"}
          ] do
        identifier =
          "com.example.#{short_name |> String.replace("_", "-") |> String.slice(0, 20)}x"

        attrs = %{@attrs | "title" => title}
        assert {:ok, %{short_name: ^short_name}} = Extensions.register(owner, identifier, attrs)
      end
    end

    test "takes a short name that is given, when it can start a tool's name", %{owner: owner} do
      attrs = Map.put(@attrs, "short_name", "desk")
      assert {:ok, %{short_name: "desk"}} = Extensions.register(owner, @identifier, attrs)

      for short_name <- ["Desk", "help desk", String.duplicate("a", 33)] do
        attrs = Map.put(@attrs, "short_name", short_name)
        assert {:error, changeset} = Extensions.register(owner, "com.example.other", attrs)
        assert %{short_name: [_message]} = errors_on(changeset)
      end
    end

    test "keeps the short name when the Extension is registered again", %{owner: owner} do
      {:ok, _first} = Extensions.register(owner, @identifier, @attrs)

      for attrs <- [%{@attrs | "title" => "Desk"}, Map.put(@attrs, "short_name", "desk")] do
        assert {:ok, %{short_name: "tickets"}} = Extensions.register(owner, @identifier, attrs)
        assert %{short_name: "tickets"} = Extensions.get_extension!(owner, @identifier)
      end
    end

    test "gives an Extension that has no short name one when it is registered again",
         %{owner: owner} do
      {:ok, _first} = Extensions.register(owner, @identifier, @attrs)
      Repo.update_all(Extension, set: [short_name: nil])

      assert {:ok, %{short_name: "desk"}} =
               Extensions.register(owner, @identifier, %{@attrs | "title" => "Desk"})

      assert %{short_name: "desk"} = Extensions.get_extension!(owner, @identifier)
    end

    test "refuses a short name that another Extension has", %{owner: owner} do
      {:ok, _first} = Extensions.register(owner, @identifier, @attrs)

      for attrs <- [@attrs, Map.merge(@attrs, %{"title" => "Desk", "short_name" => "tickets"})] do
        assert {:error, changeset} = Extensions.register(owner, "com.example.other", attrs)

        assert errors_on(changeset) == %{
                 short_name: ["is taken by another Extension; register with another short_name"]
               }
      end
    end

    test "replaces the key on each registration", %{owner: owner} do
      assert {:ok, %{key: first}} =
               Extensions.register(owner, @identifier, @attrs)

      assert {:ok, %{key: second}} =
               Extensions.register(owner, @identifier, @attrs)

      assert first != second
      assert {:ok, <<_::256>>} = Base.url_decode64(second, padding: false)
    end

    test "stores the key encrypted and keeps the ciphertext out of inspect", %{owner: owner} do
      {:ok, %{key: key}} = Extensions.register(owner, @identifier, @attrs)

      stored = Repo.get!(Extension, @identifier)
      refute stored.ciphertext =~ key
      refute inspect(stored) =~ stored.ciphertext
    end
  end

  describe "set_enabled/3" do
    setup %{owner: owner} do
      {:ok, response} = Extensions.register(owner, @identifier, @attrs)
      %{extension: Extensions.get_extension!(owner, @identifier), response: response}
    end

    test "turns the Extension off and on and keeps the rest", ctx do
      assert ctx.response.enabled

      assert {:ok, %{enabled: false}} =
               Extensions.set_enabled(ctx.owner, ctx.extension, %{"enabled" => false})

      disabled = Extensions.get_extension!(ctx.owner, @identifier)
      refute disabled.enabled

      assert {:ok, _enabled} =
               Extensions.set_enabled(ctx.owner, disabled, %{
                 "enabled" => true,
                 "websocket_url" => "ws://elsewhere.example"
               })

      enabled = Extensions.get_extension!(ctx.owner, @identifier)

      assert Map.take(enabled, [:enabled, :websocket_url, :ciphertext, :registered_at]) ==
               Map.take(ctx.extension, [:enabled, :websocket_url, :ciphertext, :registered_at])
    end

    test "without a boolean returns an error", ctx do
      for attrs <- [%{}, %{"enabled" => nil}, %{"enabled" => "off"}] do
        assert {:error, changeset} = Extensions.set_enabled(ctx.owner, ctx.extension, attrs)
        assert %{enabled: ["must be true or false"]} = errors_on(changeset)
      end
    end

    test "refuses to enable an Extension without a websocket_url", ctx do
      extension =
        ctx.extension
        |> Ecto.Changeset.change(enabled: false, websocket_url: "")
        |> Repo.update!()

      assert {:error, changeset} =
               Extensions.set_enabled(ctx.owner, extension, %{"enabled" => true})

      assert %{enabled: [_]} = errors_on(changeset)

      assert {:ok, %{enabled: true}} =
               Extensions.register(ctx.owner, @identifier, @attrs)
    end

    test "registers a disabled Extension when asked to", %{owner: owner} do
      assert {:ok, %{enabled: false}} =
               Extensions.register(owner, @identifier, %{
                 "title" => "Tickets",
                 "websocket_url" => @url,
                 "enabled" => false
               })
    end
  end

  describe "list_titles/1" do
    test "gives every user the titles, and no address", %{owner: owner} do
      {:ok, _} = Extensions.register(owner, @identifier, Map.put(@attrs, "enabled", false))
      {:ok, _} = Extensions.register(owner, "com.example.clone", %{@attrs | "title" => "Clone"})
      viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))

      assert Extensions.list_titles(viewer) == [
               %{identifier: "com.example.clone", title: "Clone", enabled: true},
               %{identifier: @identifier, title: "Tickets", enabled: false}
             ]
    end
  end

  describe "list/2" do
    test "with an invalid cursor and limit returns an error", %{owner: owner} do
      assert {:error, changeset} =
               Extensions.list(owner, %{"after" => "invalid", "limit" => "101"})

      assert %{after: _, limit: _} = errors_on(changeset)
    end
  end
end
