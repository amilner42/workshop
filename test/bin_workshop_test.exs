defmodule Workshop.BinWorkshopTest do
  @moduledoc """
  `bin/workshop` (docs/workshop.md, "bin/workshop"): it sends its token only
  to a sane address; it refuses images and releases it cannot send before
  anything is sent; `approved` fails closed on every answer it does not
  expect and reads a spent card as 13 and a withdrawn one as 14; its test
  hook runs only under the tests' variable. Then the whole loop against the
  test endpoint, served on a free port of the loopback for this test only.
  """
  use Workshop.ConnCase, async: false

  @workshop Path.expand("../bin/workshop", __DIR__)
  @sha String.duplicate("a1", 20)

  defp dir do
    d = Path.join(System.tmp_dir!(), "wsb-" <> Base.url_encode64(:crypto.strong_rand_bytes(9)))
    File.mkdir_p!(d)
    d
  end

  defp clean_env(extra) do
    [
      {"WORKSHOP_TOKEN", "t"},
      {"WORKSHOP_URL", nil},
      {"WORKSHOP_CONFIG_DIR", dir()},
      {"WORKSHOP_TEST_VERDICT", nil},
      {"WORKSHOP_ENV_PREFIX", nil},
      {"WORKSHOP_API_PATH", nil},
      {"WORKSHOP_DEFAULT_URL", nil},
      {"APP_WORKSHOP_DEFAULT_URL", nil},
      {"APP_WORKSHOP_URL", nil},
      {"APP_WORKSHOP_TOKEN", nil}
    ]
    |> Enum.reject(fn {k, _} -> List.keymember?(extra, k, 0) end)
    |> Kernel.++(extra)
  end

  defp workshop(args, input \\ "", extra \\ []) do
    d = dir()
    stdin = Path.join(d, "in")
    File.write!(stdin, input)
    hook = if match?(["--verdict" | _], args), do: "1", else: nil

    System.cmd("sh", ["-c", ~s("$0" "$@" < "$WSH_IN"), @workshop | args],
      env: clean_env([{"WORKSHOP_TEST_VERDICT", hook}, {"WSH_IN", stdin} | extra]),
      stderr_to_stdout: true
    )
  end

  defp run(args, extra \\ []) do
    System.cmd(@workshop, args, env: clean_env(extra), stderr_to_stdout: true)
  end

  # Nothing listens here: were anything sent, this would be a network
  # failure (6), never 7 or 2.
  @nowhere [{"WORKSHOP_URL", "http://127.0.0.1:9"}]

  test "with no command, its usage, 2; no token, 3; no URL, 2" do
    assert {usage, 2} = run([])
    assert usage =~ "bin/workshop wait"
    assert {_, 3} = run(["threads"], [{"WORKSHOP_TOKEN", nil}])
    assert {out, 2} = run(["threads"])
    assert out =~ "no URL"
    assert {_, 2} = run(["bogus"], @nowhere)
  end

  test "send --image refuses a file over 6 MB, 24 MB together, and an eleventh image, before anything is sent" do
    d = dir()
    small = Path.join(d, "small.png")
    File.write!(small, png())
    big = Path.join(d, "big.png")
    File.write!(big, png() <> :binary.copy(<<0>>, 6_000_001))
    send = fn args -> run(["send", "--thread", "1" | args], @nowhere) end

    assert {out, 7} = send.(["--image", small, "--image", big])
    assert out =~ "over 6 MB"
    assert {_, 2} = send.(Enum.flat_map(1..11, fn _ -> ["--image", small] end))
    assert {out, 7} = send.(["--image", Path.join(d, "missing.png")])
    assert out =~ "no image at"
    assert {out, 7} = send.(["--image", d])
    assert out =~ "not a file"

    heavy = Path.join(d, "heavy.png")
    File.write!(heavy, png() <> :binary.copy(<<0>>, 5_000_000))
    assert {out, 7} = send.(Enum.flat_map(1..5, fn _ -> ["--image", heavy] end))
    assert out =~ "over 24 MB together"
  end

  test "the verdict hook is a usage error without the tests' variable" do
    facts =
      ~s({"approval":{"id":7,"ref":"r","state":"approved","approved_by_owner":true,) <>
        ~s("answered_by":{"role_at_answer":"owner"},"spent":false,"withdrawn":false}})

    d = dir()
    stdin = Path.join(d, "in")
    File.write!(stdin, facts)

    for value <- [nil, "", "0", "true"] do
      {out, code} =
        System.cmd("sh", ["-c", ~s("$0" "$@" < "$WSH_IN"), @workshop, "--verdict", "7", "r"],
          env: clean_env([{"WORKSHOP_TEST_VERDICT", value}, {"WSH_IN", stdin}]),
          stderr_to_stdout: true
        )

      assert code == 2, inspect(value)
      refute out =~ ~r/^approved$/m
    end
  end

  test "sends its token only to https, or to this machine, and never through a user part" do
    for url <- [
          "http://localhost:x@evil.example",
          "http://127.0.0.1:1@evil.example",
          "https://app.example.com@evil.example",
          "http://evil.example",
          "http://localhost.evil.example",
          "https://app.example.com\\@evil.example",
          "https://app.example.com /x",
          "ftp://app.example.com",
          "javascript:alert(1)"
        ] do
      assert {"refused\n", 2} = workshop(["--check-url", url]), url
      assert {_, 2} = run(["threads"], [{"WORKSHOP_URL", url}]), url
    end

    for url <- [
          "https://app.example.com",
          "https://app.example.com/",
          "https://staging.example.com:8443/x",
          "http://localhost",
          "http://localhost:4485",
          "http://127.0.0.1:4000/"
        ] do
      assert {"ok\n", 0} = workshop(["--check-url", url]), url
    end
  end

  test "a spent card is never approved again; a withdrawn one never at all" do
    ref = "deploy-" <> String.duplicate("b", 40)

    facts = fn extra ->
      Jason.encode!(%{
        approval:
          Map.merge(
            %{
              id: 7,
              ref: ref,
              state: "approved",
              approved_by_owner: true,
              answered_by: %{id: "u", name: "Owner", role_at_answer: "owner"},
              spent: false,
              withdrawn: false
            },
            extra
          )
      })
    end

    assert {"approved\n", 0} = workshop(["--verdict", "7", ref], facts.(%{}))
    assert {"spent\n", 0} = workshop(["--verdict", "7", ref], facts.(%{spent: true}))
    assert {"invalid\n", 0} = workshop(["--verdict", "7", ref], facts.(%{spent: nil}))
    assert {"withdrawn\n", 0} = workshop(["--verdict", "7", ref], facts.(%{state: "withdrawn"}))
    assert {"withdrawn\n", 0} = workshop(["--verdict", "7", ref], facts.(%{withdrawn: true}))
    assert {"pending\n", 0} = workshop(["--verdict", "7", ref], facts.(%{state: "pending"}))
    assert {"declined\n", 0} = workshop(["--verdict", "7", ref], facts.(%{state: "declined"}))

    source = File.read!(@workshop)
    assert source =~ "spent) exit 13"
    assert source =~ "withdrawn) exit 14"
  end

  test "approved fails closed on every answer it does not expect" do
    ref = "deploy-" <> String.duplicate("c", 40)

    good = %{
      "id" => 7,
      "ref" => ref,
      "state" => "approved",
      "approved_by_owner" => true,
      "answered_by" => %{"id" => "u", "name" => "Owner", "role_at_answer" => "owner"},
      "spent" => false,
      "withdrawn" => false
    }

    verdict = fn input -> workshop(["--verdict", "7", ref], input) end
    with_facts = fn approval -> verdict.(Jason.encode!(%{"approval" => approval})) end
    assert {"approved\n", 0} = with_facts.(good)
    # A server older than withdrawing says nothing of it: not refused.
    assert {"approved\n", 0} = with_facts.(Map.delete(good, "withdrawn"))

    for w <- [nil, 0, "false", "no", []] do
      assert {"invalid\n", 0} = with_facts.(%{good | "withdrawn" => w}), inspect(w)
    end

    for input <- [
          "",
          "not json",
          "[]",
          "null",
          "7",
          ~s("approved"),
          "{}",
          ~s({"approval": null}),
          ~s({"approval": []}),
          ~s({"approval": "approved"}),
          ~s({"approval": 7})
        ] do
      assert {"invalid\n", 0} = verdict.(input), inspect(input)
    end

    wrong = [
      Map.delete(good, "id"),
      %{good | "id" => "7"},
      %{good | "id" => true},
      %{good | "id" => 8},
      %{good | "ref" => ref <> "0"},
      Map.delete(good, "ref"),
      %{good | "state" => "Approved"},
      %{good | "state" => "shipped"},
      Map.delete(good, "state"),
      %{good | "approved_by_owner" => false},
      %{good | "approved_by_owner" => "true"},
      Map.delete(good, "approved_by_owner"),
      %{good | "answered_by" => nil},
      %{good | "answered_by" => "Owner"},
      %{good | "answered_by" => %{"role_at_answer" => "member"}},
      %{good | "answered_by" => %{"role_at_answer" => nil}},
      Map.delete(good, "spent"),
      %{good | "spent" => nil},
      %{good | "spent" => "false"},
      %{good | "spent" => 0},
      %{Map.delete(good, "withdrawn") | "state" => "withdrawn"},
      %{good | "withdrawn" => nil},
      %{good | "withdrawn" => "false"},
      %{good | "withdrawn" => 0}
    ]

    for approval <- wrong do
      {word, 0} = with_facts.(approval)
      refute word == "approved\n", inspect(approval)
      assert word in ["invalid\n", "spent\n", "withdrawn\n"], inspect({approval, word})
    end

    # A bad card id or ref never reaches the server, and is 12.
    assert {"invalid\n", 12} = workshop(["approved", "--card", "x7", "--ref", ref])
    assert {"invalid\n", 12} = workshop(["approved", "--card", "7", "--ref", ""])
  end

  test "release refuses a bad version or sha before anything is sent" do
    assert {_, 2} = run(["release", "--version", "553", "--sha", @sha, "--text", "x"], @nowhere)
    assert {_, 2} = run(["release", "--version", "v553", "--sha", "abc", "--text", "x"], @nowhere)
    assert {_, 2} = run(["release", "--version", "v553", "--sha", @sha], @nowhere)

    assert {_, 2} =
             run(
               ["release", "--version", "v553", "--sha", @sha, "--text", "x", "--thread", "a"],
               @nowhere
             )

    assert {_, 2} = run(["releases", "--before", "x"], @nowhere)
    assert {_, 2} = run(["release", "--sha", @sha, "--text", "x", "--version"], @nowhere)
    assert {_, 2} = run(["release", "--version"], @nowhere)
  end

  test "release takes a 64-hex commit (a SHA-256 repository's); 63, 65 or non-hex never leave" do
    sha256 = String.duplicate("c3", 32)
    # Past the check: only the unreachable address stops it (6, not 2).
    assert {_, 6} = run(["release", "--version", "v1", "--sha", sha256, "--text", "x"], @nowhere)

    for bad <- [String.slice(sha256, 0, 63), sha256 <> "c", String.duplicate("g", 64)] do
      assert {_, 2} = run(["release", "--version", "v1", "--sha", bad, "--text", "x"], @nowhere),
             bad
    end
  end

  test "release leaves no temp file behind when it is refused" do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)

    server =
      spawn(fn ->
        {:ok, sock} = :gen_tcp.accept(listen)
        {:ok, _} = :gen_tcp.recv(sock, 0, 5000)

        :gen_tcp.send(
          sock,
          "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
        )

        :gen_tcp.close(sock)
      end)

    d = dir()

    {_, code} =
      run(["release", "--version", "v1", "--sha", @sha, "--text", "x"], [
        {"WORKSHOP_URL", "http://127.0.0.1:#{port}"},
        {"TMPDIR", d}
      ])

    assert code == 4
    assert File.ls!(d) == []
    Process.exit(server, :kill)
    :gen_tcp.close(listen)
  end

  test "the env file: mode 600, and the prefix's names first" do
    d = dir()
    file = Path.join(d, "workshop.env")
    File.write!(file, "WORKSHOP_TOKEN=plain\nWORKSHOP_URL=http://evil.example\n")
    File.chmod!(file, 0o644)
    env = [{"WORKSHOP_TOKEN", nil}, {"WORKSHOP_CONFIG_DIR", d}]
    assert {out, 3} = run(["threads"], env)
    assert out =~ "must be mode 600"
    File.chmod!(file, 0o600)
    # The file's URL is read (and refused: no request is made).
    assert {out, 2} = run(["threads"], env)
    assert out =~ "evil.example"

    # With a prefix, its names are read first (the refused URL names which).
    File.write!(
      file,
      "WORKSHOP_URL=http://plain.example\nAPP_WORKSHOP_URL=http://prefixed.example\nAPP_WORKSHOP_TOKEN=t\n"
    )

    assert {out, 2} = run(["threads"], [{"WORKSHOP_ENV_PREFIX", "APP_"} | env])
    assert out =~ "prefixed.example"
    assert {out, 2} = run(["threads"], env)
    assert out =~ "plain.example"
    # The environment's URL beats the file's.
    assert {out, 2} = run(["threads"], [{"WORKSHOP_URL", "http://env.example"} | env])
    assert out =~ "env.example"

    # Under a prefix the plain names count nowhere: the prefix's token in
    # the environment and only a plain URL in the file stop at "no URL",
    # and nothing is sent to that URL.
    File.write!(file, "WORKSHOP_URL=http://plain.example\nWORKSHOP_TOKEN=plain\n")

    mixed = [
      {"WORKSHOP_ENV_PREFIX", "APP_"},
      {"APP_WORKSHOP_TOKEN", "t"},
      {"WORKSHOP_URL", "http://env-plain.example"} | env
    ]

    assert {out, 2} = run(["threads"], mixed)
    assert out =~ "no URL: set APP_WORKSHOP_URL"
    refute out =~ "plain.example"

    # ... and a plain token, in either place, is no token for the prefix.
    File.write!(file, "APP_WORKSHOP_URL=http://127.0.0.1:9\nWORKSHOP_TOKEN=plain\n")

    assert {out, 3} =
             run(["threads"], [{"WORKSHOP_ENV_PREFIX", "APP_"}, {"WORKSHOP_TOKEN", "plain"} | env])

    assert out =~ "no token: set APP_WORKSHOP_TOKEN"
  end

  test "WORKSHOP_DEFAULT_URL only when neither the environment nor the env file names a URL" do
    default = [{"WORKSHOP_DEFAULT_URL", "http://default.example"}]

    # Nothing names a URL: the default is used, said on stderr with its
    # origin, and checked as any URL is (refused here: no request is made).
    assert {out, 2} = run(["threads"], default)
    assert out =~ "workshop: no URL set; using the default, http://default.example\n"

    # The environment's URL wins.
    assert {out, 2} = run(["threads"], [{"WORKSHOP_URL", "http://env.example"} | default])
    assert out =~ "env.example"
    refute out =~ "default"

    # The env file's URL wins, whether the token comes from the file ...
    d = dir()
    file = Path.join(d, "workshop.env")
    File.write!(file, "WORKSHOP_TOKEN=t\nWORKSHOP_URL=http://file.example\n")
    File.chmod!(file, 0o600)
    env = [{"WORKSHOP_TOKEN", nil}, {"WORKSHOP_CONFIG_DIR", d} | default]
    assert {out, 2} = run(["threads"], env)
    assert out =~ "file.example"
    refute out =~ "default"

    # ... or from the environment: a URL in the file is never passed over.
    from_env = [{"WORKSHOP_TOKEN", "t"}, {"WORKSHOP_CONFIG_DIR", d} | default]
    assert {out, 2} = run(["threads"], from_env)
    assert out =~ "file.example"
    refute out =~ "default"

    # A file without a URL: the default.
    File.write!(file, "WORKSHOP_TOKEN=t\n")
    assert {out, 2} = run(["threads"], env)
    assert out =~ "using the default, http://default.example"

    # Under a prefix only the prefixed default counts: one app's token never
    # goes to another's default.
    prefixed = [
      {"WORKSHOP_ENV_PREFIX", "APP_"},
      {"APP_WORKSHOP_DEFAULT_URL", "http://prefixed-default.example:8443/x"} | default
    ]

    assert {out, 2} =
             run(["threads"], [{"WORKSHOP_TOKEN", nil}, {"APP_WORKSHOP_TOKEN", "t"} | prefixed])

    assert out =~ "using the default, http://prefixed-default.example:8443\n"

    assert {out, 2} =
             run(["threads"], [
               {"WORKSHOP_ENV_PREFIX", "APP_"},
               {"APP_WORKSHOP_TOKEN", "t"} | default
             ])

    assert out =~ "no URL"
    refute out =~ "default.example"

    # Unset: no URL, as before.
    assert {out, 2} = run(["threads"])
    assert out =~ "no URL"
  end

  describe "against the test endpoint" do
    setup do
      {:ok, server} =
        Bandit.start_link(plug: Workshop.TestEndpoint, port: 0, ip: :loopback, startup_log: false)

      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
      on_exit(fn -> Process.exit(server, :normal) end)
      %{url: "http://127.0.0.1:#{port}", config: dir()}
    end

    defp live(c, args, extra \\ []) do
      System.cmd(@workshop, args,
        env:
          clean_env([
            {"WORKSHOP_URL", c.url},
            {"WORKSHOP_TOKEN", token()},
            {"WORKSHOP_CONFIG_DIR", c.config} | extra
          ]),
        stderr_to_stdout: true
      )
    end

    test "a SHA-256 host: a 64-hex deploy card and merge card, approved, spent, released", c do
      owner = account("owner")
      sha256 = String.duplicate("c3", 32)
      {out, 0} = live(c, ["send", "--new", "Ship it", "--text", "Ready."])
      thread = Jason.decode!(out)["thread"]["id"]

      for kind <- ["merge", "deploy"] do
        ref = kind <> "-" <> sha256

        {id, 0} =
          live(c, ["approval", "--thread", "#{thread}", "--title", "Ship", "--ref", ref])

        id = String.trim(id)
        assert {"pending\n", 10} = live(c, ["approved", "--card", id, "--ref", ref])

        owner
        |> signed_in()
        |> post("/papi/workshop/messages/#{id}/answer", %{"answer" => "approve"})
        |> json_response(200)

        assert {"approved\n", 0} = live(c, ["approved", "--card", id, "--ref", ref])
        # Another ref, the 40-hex prefix of the same commit included, is not this card's.
        assert {"invalid\n", 12} =
                 live(c, ["approved", "--card", id, "--ref", String.slice(ref, 0, 47)])

        if kind == "deploy" do
          assert {_, 0} = live(c, ["spend", "--card", id])
          assert {"spent\n", 13} = live(c, ["approved", "--card", id, "--ref", ref])

          # An uppercase commit is lowercased by the CLI, as the server does.
          {out, 0} =
            live(c, [
              "release",
              "--version",
              "v9",
              "--sha",
              String.upcase(sha256),
              "--text",
              "Shipped."
            ])

          assert Jason.decode!(out)["release"]["sha"] == sha256

          card =
            owner
            |> signed_in()
            |> get("/papi/workshop/threads/#{thread}")
            |> json_response(200)
            |> Map.fetch!("messages")
            |> Enum.find(&("#{&1["id"]}" == id))
            |> Map.fetch!("card")

          assert card["live_in"] == "v9"
        end
      end

      # A long ref of any other shape: the server's 422, exit 5, no card.
      assert {out, 5} =
               live(c, [
                 "approval",
                 "--thread",
                 "#{thread}",
                 "--title",
                 "X",
                 "--ref",
                 "x" <> sha256 <> "c"
               ])

      assert out =~ "422"
    end

    test "a WORKSHOP_DEFAULT_URL that names the app is where the request goes", c do
      {out, 0} =
        System.cmd(@workshop, ["whoami"],
          env:
            clean_env([
              {"WORKSHOP_DEFAULT_URL", c.url},
              {"WORKSHOP_TOKEN", token()},
              {"WORKSHOP_CONFIG_DIR", c.config}
            ]),
          stderr_to_stdout: true
        )

      [said, json] = String.split(out, "\n", trim: true)
      assert said == "workshop: no URL set; using the default, #{c.url}"
      assert Jason.decode!(json)["agent"]["kind"] == "deployer"
    end

    test "an aside is never the agent's: wait, thread, threads and file pass over it", c do
      owner = account("owner")
      member = account("member")
      cursor = Workshop.Store.latest_id()

      # A thread started by an aside: not there for the agent at all.
      hidden =
        owner
        |> signed_in()
        |> post("/papi/workshop/threads", %{
          "text" => "@#{member.name} psst",
          "images" => [png_upload()]
        })
        |> json_response(200)

      [%{"id" => hidden_file}] = hidden["message"]["images"]
      hidden_thread = hidden["thread"]["id"]

      {out, 0} = live(c, ["send", "--new", "Plans", "--text", "Ready?"])
      thread = Jason.decode!(out)["thread"]["id"]

      aside =
        owner
        |> signed_in()
        |> post("/papi/workshop/threads/#{thread}/messages", %{"text" => "@#{member.name} roast"})
        |> json_response(200)

      assert aside["message"]["aside"]

      plain =
        member
        |> signed_in()
        |> post("/papi/workshop/threads/#{thread}/messages", %{"text" => "Yes"})
        |> json_response(200)

      {out, 0} = live(c, ["wait", "--after", "#{cursor}"])
      [line, said] = String.split(out, "\n", trim: true)
      assert %{"text" => "Yes", "id" => id} = Jason.decode!(line)
      assert id == plain["message"]["id"]
      assert Jason.decode!(said) == %{"cursor" => id}
      refute out =~ "roast"
      refute out =~ "psst"

      {out, 0} = live(c, ["thread", "#{thread}"])
      assert Enum.map(Jason.decode!(out)["messages"], & &1["text"]) == ["Ready?", "Yes"]

      {out, 0} = live(c, ["threads"])
      ids = Enum.map(Jason.decode!(out)["threads"], & &1["id"])
      assert thread in ids
      refute hidden_thread in ids

      assert {_, 4} = live(c, ["thread", "#{hidden_thread}"])
      assert {_, 4} = live(c, ["file", "#{hidden_file}", "--out", Path.join(dir(), "x.png")])
    end

    test "rename names a thread until a person does; then 15 and the person's name stands", c do
      owner = account("owner")
      {out, 0} = live(c, ["send", "--new", "Can uploads go faster", "--text", "Can it?"])
      thread = Jason.decode!(out)["thread"]["id"]

      {out, 0} = live(c, ["rename", "--thread", "#{thread}", "--title", "upload-speed"])
      assert Jason.decode!(out)["thread"]["title"] == "upload-speed"
      {out, 0} = live(c, ["rename", "--thread", "#{thread}", "--title", "upload-retry-button"])
      assert Jason.decode!(out)["thread"]["title"] == "upload-retry-button"

      owner
      |> signed_in()
      |> post("/papi/workshop/threads/#{thread}/title", %{"title" => "Uploads"})
      |> json_response(200)

      assert {out, 15} = live(c, ["rename", "--thread", "#{thread}", "--title", "other-name"])
      assert out =~ "A person named this thread."
      {out, 0} = live(c, ["thread", "#{thread}"])
      assert Jason.decode!(out)["thread"]["title"] == "Uploads"

      {out, 0} =
        live(c, ["status", "--thread", "#{thread}", "--state", "queued", "--text", "behind x"])

      assert Jason.decode!(out)["status"]["state"] == "queued"
      {out, 0} = live(c, ["status", "--thread", "#{thread}", "--clear"])
      assert Jason.decode!(out)["status"] == nil

      assert {_, 4} = live(c, ["rename", "--thread", "999999", "--title", "nothing-there"])
      assert {_, 2} = live(c, ["rename", "--thread", "#{thread}"])
    end

    test "docs: orientation, list, new, get, put, edit, history, restore, delete, tags; 19 on a stale base",
         c do
      note = Workshop.Docs.note()

      {out, 0} = live(c, ["orientation"])
      assert %{"note" => ^note, "doc" => %{"orientation" => true}} = Jason.decode!(out)
      {out, 0} = live(c, ["orientation", "--raw"])
      assert [^note | _] = String.split(out, "\n")

      {_, 0} =
        live(c, ["tag", "add", "area:ci", "--description", "The build.", "--color", "blue"])

      body = Path.join(c.config, "body.md")
      File.write!(body, "Run the gate.\nThen ship.\n")

      {out, 0} =
        live(c, [
          "doc",
          "new",
          "--title",
          "Deploys",
          "--why",
          "A start.",
          "--tag",
          "area:ci",
          "--file",
          body
        ])

      assert %{
               "doc" => %{
                 "slug" => "deploys",
                 "version" => 1,
                 "body" => "Run the gate.\nThen ship.\n"
               }
             } =
               Jason.decode!(out)

      assert {_, 2} = live(c, ["doc", "new", "--title", "No why", "--text", "x"])

      assert {out, 5} =
               live(c, [
                 "doc",
                 "new",
                 "--title",
                 "Bad",
                 "--why",
                 "w",
                 "--text",
                 "x",
                 "--tag",
                 "nope"
               ])

      assert out =~ "422"

      {out, 0} = live(c, ["docs", "--tag", "area:ci"])
      assert [%{"slug" => "deploys"}] = Jason.decode!(out)["docs"]
      {out, 0} = live(c, ["docs", "--q", "gate"])
      assert [%{"slug" => "deploys"}] = Jason.decode!(out)["docs"]

      File.write!(body, "Run bin/gate.\n")

      {out, 0} =
        live(c, ["doc", "put", "deploys", "--base", "1", "--why", "The command.", "--file", body])

      assert Jason.decode!(out)["doc"]["version"] == 2

      assert {out, 19} =
               live(c, ["doc", "put", "deploys", "--base", "1", "--why", "Stale.", "--file", body])

      assert out =~ "version 2"

      {out, 0} =
        live(c, [
          "doc",
          "edit",
          "deploys",
          "--base",
          "2",
          "--why",
          "The flag.",
          "--replace",
          "bin/gate",
          "--with",
          "bin/gate --tip"
        ])

      assert Jason.decode!(out)["doc"]["body"] == "Run bin/gate --tip.\n"

      assert {out, 5} =
               live(c, [
                 "doc",
                 "edit",
                 "deploys",
                 "--base",
                 "3",
                 "--why",
                 "w",
                 "--replace",
                 "nothing",
                 "--with",
                 "x"
               ])

      assert out =~ "matches 0 times"

      assert {_, 2} =
               live(c, ["doc", "edit", "deploys", "--base", "3", "--why", "w", "--replace", "x"])

      {out, 0} = live(c, ["doc", "get", "deploys", "--version", "1", "--raw"])
      assert out == note <> "\nRun the gate.\nThen ship.\n\n"

      {out, 0} = live(c, ["doc", "history", "deploys"])

      assert Enum.map(Jason.decode!(out)["versions"], & &1["why"]) == [
               "The flag.",
               "The command.",
               "A start."
             ]

      {out, 0} = live(c, ["doc", "restore", "deploys", "--version", "1", "--why", "Back."])
      assert Jason.decode!(out)["doc"]["version"] == 4

      {_, 0} = live(c, ["tag", "edit", "area:ci", "--slug", "area:build"])
      {out, 0} = live(c, ["tags"])
      assert [%{"slug" => "area:build", "count" => 1}] = Jason.decode!(out)["tags"]
      {_, 0} = live(c, ["tag", "delete", "area:build"])

      {out, 0} = live(c, ["doc", "delete", "deploys", "--why", "Old."])
      assert Jason.decode!(out)["doc"]["deleted"]
      assert {out, 5} = live(c, ["doc", "delete", "orientation", "--why", "x"])
      assert out =~ "cannot be deleted"
      assert {_, 2} = live(c, ["doc", "get", "Not A Slug"])
      assert {_, 4} = live(c, ["doc", "get", "nothing-here"])

      # A line or paragraph separator in a doc never reaches the terminal.
      {_, 0} =
        live(c, ["doc", "new", "--title", "Seps", "--why", "w", "--text", "a\u2028b\u2029c"])

      {out, 0} = live(c, ["doc", "get", "seps", "--raw"])
      assert out =~ "abc"
      refute out =~ "\u2028"
      refute out =~ "\u2029"

      # The old commands are gone.
      for gone <- [
            ["brief"],
            ["facts"],
            ["fact", "get", "1"],
            ["truths"],
            ["send", "--thread", "1", "--text", "x", "--cite", "1"]
          ] do
        assert {_, 2} = live(c, gone), inspect(gone)
      end
    end

    @tag :pg_query_role
    test "queries: new, get, put, history, restore, run (rows as JSON lines, cut said), delete",
         c do
      Workshop.Queries.Runs.clear()
      note = Workshop.Queries.note()
      sql = Path.join(c.config, "q.sql")
      File.write!(sql, "SELECT g AS n FROM generate_series(1, 3) g\n")

      {out, 0} =
        live(c, [
          "query",
          "new",
          "three",
          "--description",
          "Three rows.",
          "--why",
          "A start.",
          "--file",
          sql
        ])

      assert %{"query" => %{"name" => "three", "version" => 1}, "note" => ^note} =
               Jason.decode!(out)

      {out, 0} = live(c, ["query", "run", "three"])
      lines = out |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)

      assert [%{"note" => ^note}, %{"columns" => ["n"]}, [1], [2], [3], %{"truncated" => false}] =
               lines

      {_, 0} =
        live(c, [
          "query",
          "put",
          "three",
          "--base",
          "1",
          "--why",
          "Many.",
          "--text",
          "SELECT g FROM generate_series(1, 5000) g"
        ])

      {out, 0} = live(c, ["query", "run", "three", "--fresh"])

      assert out
             |> String.split("\n", trim: true)
             |> List.last()
             |> Jason.decode!()
             |> Map.fetch!("truncated")

      {out, 0} = live(c, ["query", "get", "three", "--version", "1", "--raw"])
      assert out == note <> "\nSELECT g AS n FROM generate_series(1, 3) g\n"

      {out, 0} = live(c, ["query", "history", "three"])
      assert Enum.map(Jason.decode!(out)["versions"], & &1["why"]) == ["Many.", "A start."]

      {_, 0} = live(c, ["query", "restore", "three", "--version", "1", "--why", "Back."])

      {_, 0} =
        live(c, [
          "query",
          "put",
          "three",
          "--base",
          "3",
          "--why",
          "Broken.",
          "--text",
          "SELECT * FROM nothing_here"
        ])

      # The error can carry a row's value: the note comes first there too.
      assert {out, 5} = live(c, ["query", "run", "three"])
      assert [note, error] = out |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
      assert note["note"] =~ "data"
      assert error["error"] =~ "nothing_here"

      {out, 0} = live(c, ["queries"])
      assert [%{"name" => "three"}] = Jason.decode!(out)["queries"]
      {_, 0} = live(c, ["query", "delete", "three", "--why", "Done."])
      assert {_, 2} = live(c, ["query", "get", "Not-A-Name"])
      assert {_, 4} = live(c, ["query", "get", "missing"])
    end

    @tag :pg_superuser
    test "queries off on this database role: query run prints why and exits 16", c do
      sql = Path.join(c.config, "q.sql")
      File.write!(sql, "SELECT 1 AS n\n")

      {_, 0} =
        live(c, [
          "query",
          "new",
          "one",
          "--description",
          "One.",
          "--why",
          "A start.",
          "--file",
          sql
        ])

      Application.put_env(:workshop, :query_repo, Workshop.QueryAdminRepo)
      Workshop.Queries.Runs.clear()

      try do
        assert {out, 16} = live(c, ["query", "run", "one"])
        assert out =~ "Queries are off: this app connects to its database as a superuser."
      after
        Application.put_env(:workshop, :query_repo, Workshop.QueryTestRepo)
        Workshop.Queries.Guard.forget(Workshop.QueryAdminRepo)
      end
    end

    test "views: new, edit, the board, docs through a view, delete", c do
      {_, 0} = live(c, ["tag", "add", "status:todo", "--description", "Not started."])
      {_, 0} = live(c, ["tag", "add", "status:doing", "--description", "On it."])
      {out, 0} = live(c, ["tag", "edit", "status:todo", "--position", "1"])
      assert Jason.decode!(out)["tag"]["position"] == 1
      {out, 0} = live(c, ["tag", "edit", "status:doing", "--position", "02"])
      assert Jason.decode!(out)["tag"]["position"] == 2
      assert {_, 2} = live(c, ["tag", "edit", "status:doing", "--position", "two"])

      {_, 0} =
        live(c, [
          "doc",
          "new",
          "--title",
          "One",
          "--why",
          "w",
          "--tag",
          "status:todo",
          "--text",
          "b"
        ])

      {out, 0} =
        live(c, [
          "view",
          "new",
          "--name",
          "Work board",
          "--group-by",
          "status",
          "--layout",
          "board"
        ])

      assert %{"view" => %{"slug" => "work-board"}} = Jason.decode!(out)

      {out, 0} =
        live(c, ["view", "edit", "work-board", "--sort", "title", "--tag", "status:todo"])

      assert Jason.decode!(out)["view"]["tags"] == ["status:todo"]
      {out, 0} = live(c, ["views"])
      assert [%{"slug" => "work-board"}] = Jason.decode!(out)["views"]
      {out, 0} = live(c, ["board", "work-board"])

      assert Enum.map(Jason.decode!(out)["columns"], & &1["tag"]) == [
               "status:todo",
               "status:doing",
               "none"
             ]

      {out, 0} = live(c, ["tag", "edit", "status:todo", "--position", "none"])
      assert Jason.decode!(out)["tag"]["position"] == nil
      {out, 0} = live(c, ["docs", "--view", "work-board", "--column", "status:todo"])
      assert [%{"title" => "One"}] = Jason.decode!(out)["docs"]
      {_, 0} = live(c, ["view", "delete", "work-board"])
      assert {_, 4} = live(c, ["board", "work-board"])
      assert {_, 2} = live(c, ["view", "new"])
    end

    test "searching: questions first, docs --q with snippets, a section alone", c do
      body =
        "Intro.\n\n## Approving\n\nAn owner approves a deploy by a tap.\n\n## Mail\n\nPostmark."

      {_, 0} =
        live(c, ["doc", "new", "--title", "Shipping", "--why", "A start.", "--text", body])

      {_, 0} =
        live(c, [
          "doc",
          "question",
          "add",
          "shipping",
          "--text",
          "Who can approve a deploy?",
          "--why",
          "Asked."
        ])

      {out, 0} = live(c, ["questions", "--q", "who approves deploys"])
      found = Jason.decode!(out)
      assert found["note"] == Workshop.Docs.note()
      assert found["matched"] == "all"

      assert [
               %{
                 "question" => "Who can approve a deploy?",
                 "slug" => "shipping",
                 "title" => "Shipping"
               }
             ] =
               found["questions"]

      {out, 0} = live(c, ["questions"])

      assert [%{"slug" => "shipping", "questions" => ["Who can approve a deploy?"]}] =
               Jason.decode!(out)["docs"]

      {out, 0} = live(c, ["docs", "--q", "approves deploy"])
      found = Jason.decode!(out)
      assert found["matched"] == "all"
      assert [%{"slug" => "shipping", "matched_in" => ["question", "body"]} = hit] = found["docs"]
      assert [%{"heading" => "Approving", "text" => text}] = hit["snippets"]
      assert text =~ "approves a deploy"

      {out, 0} = live(c, ["doc", "get", "shipping", "--section", "approving"])
      assert Jason.decode!(out)["section"]["text"] =~ "## Approving"

      {out, 0} = live(c, ["doc", "get", "shipping", "--section", "Mail", "--raw"])
      assert out == Workshop.Docs.note() <> "\n## Mail\n\nPostmark.\n"

      assert {_, 5} = live(c, ["doc", "get", "shipping", "--section", "Billing"])
      assert {_, 2} = live(c, ["doc", "history", "shipping", "--section", "Mail"])
      assert {_, 2} = live(c, ["questions", "--offset", "x"])
    end

    test "docs in the chat: --thread lines, questions, docs --q answers, send --chart", c do
      {out, 0} = live(c, ["send", "--new", "Signups", "--text", "Counting."])
      t = Jason.decode!(out)["thread"]["id"]

      {out, 0} =
        live(c, [
          "doc",
          "new",
          "--title",
          "Signups",
          "--why",
          "A start.",
          "--text",
          "Words.",
          "--thread",
          "#{t}"
        ])

      assert %{"doc" => %{"slug" => "signups"}} = Jason.decode!(out)

      {out, 0} =
        live(c, [
          "doc",
          "question",
          "add",
          "signups",
          "--text",
          "How many users signed up?",
          "--why",
          "Asked here.",
          "--thread",
          "#{t}"
        ])

      assert Jason.decode!(out)["doc"]["questions"] == ["How many users signed up?"]
      assert {_, 2} = live(c, ["doc", "question", "drop", "signups", "--text", "x", "--why", "w"])

      {out, 0} = live(c, ["docs", "--q", "users signed"])

      assert [%{"slug" => "signups", "question" => "How many users signed up?"}] =
               Jason.decode!(out)["answers"]

      [%{changes: 2}] = Workshop.Docs.Links.events(t, 0)

      {out, 0} =
        live(c, [
          "send",
          "--thread",
          "#{t}",
          "--text",
          "Here:",
          "--chart",
          "signups-by-day",
          "--chart-type",
          "line",
          "--x",
          "day",
          "--y",
          "n"
        ])

      assert Jason.decode!(out)["message"]["text"] ==
               "Here:\n\n```chart\nquery: signups-by-day\ndraw: line\nx: day\ny: n\n```"

      assert {_, 2} = live(c, ["send", "--thread", "#{t}", "--text", "x", "--chart-type", "line"])
      assert {_, 2} = live(c, ["send", "--thread", "#{t}", "--chart", "Bad Name"])
    end

    test "ask: a form from flags or a file; withdraw", c do
      {out, 0} = live(c, ["send", "--new", "Looks", "--text", "Two questions."])
      t = Jason.decode!(out)["thread"]["id"]

      {out, 0} =
        live(c, [
          "ask",
          "--thread",
          "#{t}",
          "--intro",
          "Before I start.",
          "--q",
          "Look|Which look?|Calm modern|Arcade",
          "--q",
          "Sounds|Which sounds?|Pops|Clicks|None",
          "--multi"
        ])

      %{"form_id" => id, "message" => %{"kind" => "form"}} = Jason.decode!(out)
      form = Workshop.Forms.get(id)
      assert form.intro == "Before I start."

      assert Enum.map(form.questions, &{&1.header, &1.multi, length(&1.options)}) == [
               {"Look", false, 2},
               {"Sounds", true, 3}
             ]

      file = Path.join(c.config, "form.json")

      File.write!(
        file,
        Jason.encode!(%{
          questions: [
            %{
              header: "Size",
              question: "How big?",
              options: [%{label: "Small", recommended: true}, %{label: "Large"}]
            }
          ]
        })
      )

      {out, 0} = live(c, ["ask", "--thread", "#{t}", "--file", file])
      %{"form_id" => id2} = Jason.decode!(out)
      assert hd(Workshop.Forms.get(id2).questions).options |> hd() |> Map.fetch!(:recommended)

      {out, 0} = live(c, ["ask", "withdraw", "#{id2}"])
      assert Jason.decode!(out)["state"] == "withdrawn"
      assert {_, 5} = live(c, ["ask", "withdraw", "#{id2}"])
      assert {_, 2} = live(c, ["ask", "--thread", "#{t}", "--q", "Too|short"])
      assert {_, 2} = live(c, ["ask", "--thread", "#{t}"])
    end

    test "send --cell and --grid: mocks as a table of variants by pages", c do
      {out, 0} = live(c, ["send", "--new", "Mocks", "--text", "Coming."])
      t = Jason.decode!(out)["thread"]["id"]
      paths = for i <- 1..3, do: Path.join(c.config, "m#{i}.png")
      for p <- paths, do: File.write!(p, Workshop.Fixtures.png())
      [a, b, d] = paths

      {out, 0} =
        live(c, [
          "send",
          "--thread",
          "#{t}",
          "--text",
          "Two looks.",
          "--cell",
          "Calm modern|Start=#{a}",
          "--cell",
          "Arcade|Start=#{b}",
          "--cell",
          "Calm modern|Win=#{d}"
        ])

      id = Jason.decode!(out)["message"]["id"]
      grid = Workshop.Grids.of_messages([id])[id]
      assert grid.variants == ["Calm modern", "Arcade"]
      assert grid.pages == ["Start", "Win"]
      assert Enum.map(grid.cells, &{&1.variant, &1.page}) == [{0, 0}, {1, 0}, {0, 1}]

      file = Path.join(c.config, "grid.json")

      File.write!(
        file,
        Jason.encode!(%{
          variants: ["A", "B"],
          pages: ["P"],
          cells: [%{variant: "B", page: "P", image: a}, %{variant: "A", page: "P", image: b}]
        })
      )

      {out, 0} = live(c, ["send", "--thread", "#{t}", "--text", "Again.", "--grid", file])
      id = Jason.decode!(out)["message"]["id"]
      assert Enum.map(Workshop.Grids.of_messages([id])[id].cells, & &1.variant) == [1, 0]

      assert {_, 2} = live(c, ["send", "--thread", "#{t}", "--text", "x", "--cell", "no-equals"])
    end

    test "the loop: send, wait, a card, its answer, approved, spend, withdraw, a release", c do
      owner = account("owner")
      member = account("member")

      {out, 0} =
        live(c, ["send", "--new", "The level sheet", "--text", "Ready?", "--reply", "Yes"])

      sent = Jason.decode!(out)
      thread = sent["thread"]["id"]
      assert sent["message"]["replies"] == ["Yes"]

      # A first wait starts from now; a member writes; the wait answers.
      task = Task.async(fn -> live(c, ["wait"]) end)
      Process.sleep(1500)

      member
      |> signed_in()
      |> post("/papi/workshop/threads/#{thread}/messages", %{"text" => "Bigger, please"})
      |> json_response(200)

      {out, 0} = Task.await(task, 30_000)
      [line, cursor] = String.split(out, "\n", trim: true)

      assert %{"text" => "Bigger, please", "role" => "member", "name" => name} =
               Jason.decode!(line)

      assert name == member.name
      assert %{"cursor" => n} = Jason.decode!(cursor)
      assert File.read!(Path.join(c.config, "workshop.cursor")) == "#{n}\n"

      # With an image, from a path with a comma and a ;type= in it.
      d = dir()
      odd = Path.join(d, "a,b;type=text%2Fhtml.png")
      File.write!(odd, png())
      {out, 0} = live(c, ["send", "--thread", "#{thread}", "--image", odd])
      [file_id] = Jason.decode!(out)["message"]["file_ids"]
      saved = Path.join(d, "out.png")
      assert {_, 0} = live(c, ["file", "#{file_id}", "--out", saved])
      assert File.read!(saved) == png()

      ref = "deploy-" <> @sha

      {id, 0} =
        live(c, [
          "approval",
          "--thread",
          "#{thread}",
          "--title",
          "Ship",
          "--body",
          "Two fixes",
          "--ref",
          ref
        ])

      id = String.trim(id)
      assert {"pending\n", 10} = live(c, ["approved", "--card", id, "--ref", ref])
      assert {"invalid\n", 12} = live(c, ["approved", "--card", id, "--ref", ref <> "x"])

      owner
      |> signed_in()
      |> post("/papi/workshop/messages/#{id}/answer", %{"answer" => "approve"})
      |> json_response(200)

      assert {"approved\n", 0} = live(c, ["approved", "--card", id, "--ref", ref])
      assert {_, 0} = live(c, ["spend", "--card", id])
      assert {"spent\n", 13} = live(c, ["approved", "--card", id, "--ref", ref])

      {other, 0} =
        live(c, ["approval", "--thread", "#{thread}", "--title", "Or", "--ref", "choice-b"])

      other = String.trim(other)
      assert {_, 0} = live(c, ["withdraw", "--card", other])
      assert {"withdrawn\n", 14} = live(c, ["approved", "--card", other, "--ref", "choice-b"])

      owner
      |> signed_in()
      |> post("/papi/workshop/messages/#{other}/answer", %{"answer" => "decline"})
      |> response(409)

      assert {_, 0} =
               live(c, ["status", "--thread", "#{thread}", "--state", "building", "--text", "it"])

      assert {out, 5} = live(c, ["status", "--thread", "#{thread}", "--state", "napping"])
      assert out =~ "422"

      {out, 0} =
        live(c, [
          "release",
          "--version",
          "v7",
          "--sha",
          @sha,
          "--text",
          "Bigger sheet.",
          "--thread",
          "#{thread}"
        ])

      assert Jason.decode!(out)["release"]["threads"] == [
               %{"id" => thread, "title" => "The level sheet"}
             ]

      {out, 0} = live(c, ["releases"])
      assert [%{"version" => "v7"}] = Jason.decode!(out)["releases"]
      {out, 0} = live(c, ["threads"])
      assert Enum.any?(Jason.decode!(out)["threads"], &(&1["id"] == thread))
      {out, 0} = live(c, ["thread", "#{thread}"])
      assert length(Jason.decode!(out)["messages"]) >= 4

      # A wrong token is 4; under a prefix only the prefix's names are read.
      assert {_, 4} = live(c, ["threads"], [{"WORKSHOP_TOKEN", "wrong-" <> token()}])

      assert {_, 0} =
               live(c, ["threads"], [
                 {"WORKSHOP_TOKEN", "wrong"},
                 {"WORKSHOP_ENV_PREFIX", "APP_"},
                 {"APP_WORKSHOP_TOKEN", token()},
                 {"APP_WORKSHOP_URL", c.url}
               ])

      # The plain URL is not the prefix's: nothing is sent to it.
      assert {out, 2} =
               live(c, ["threads"], [
                 {"WORKSHOP_ENV_PREFIX", "APP_"},
                 {"APP_WORKSHOP_TOKEN", token()}
               ])

      assert out =~ "no URL: set APP_WORKSHOP_URL"

      # Another mount path names nothing here.
      assert {_, 4} = live(c, ["threads"], [{"WORKSHOP_API_PATH", "/api/other"}])
    end

    test "a builder: whoami, its own threads, a handover; refused (8) wherever it may not go",
         c do
      owner = account("owner")
      member = account("member")
      {:ok, %{token: bt, id: bid}} = Workshop.Agents.mint(member.name, true)
      Workshop.Store.put_route_pref(member.id, "mine")
      as_builder = [{"WORKSHOP_TOKEN", bt}]

      {out, 0} = live(c, ["whoami"], as_builder)

      assert %{"agent" => %{"id" => ^bid, "name" => name, "kind" => "builder"}} =
               Jason.decode!(out)

      assert name == member.name <> "'s agent"

      refute out =~ bt
      {out, 0} = live(c, ["whoami"])
      assert Jason.decode!(out)["agent"]["kind"] == "deployer"

      mine =
        member
        |> signed_in()
        |> post("/papi/workshop/threads", %{"text" => "Bigger"})
        |> json_response(200)

      tb = mine["thread"]["id"]
      {out, 0} = live(c, ["send", "--new", "Deploys", "--text", "Hi"])
      td = Jason.decode!(out)["thread"]["id"]

      assert {_, 0} = live(c, ["send", "--thread", "#{tb}", "--text", "On it"], as_builder)

      assert {_, 0} =
               live(c, ["status", "--thread", "#{tb}", "--state", "building"], as_builder)

      assert {_, 0} =
               live(c, ["rename", "--thread", "#{tb}", "--title", "bigger-levels"], as_builder)

      ref = "deploy-" <> @sha
      card = card(td, ref)

      owner
      |> signed_in()
      |> post("/papi/workshop/messages/#{card.id}/answer", %{"answer" => "approve"})
      |> json_response(200)

      refusals = [
        ["send", "--thread", "#{td}", "--text", "Mine now"],
        ["status", "--thread", "#{td}", "--state", "building"],
        ["rename", "--thread", "#{td}", "--title", "mine-now"],
        ["approval", "--thread", "#{tb}", "--title", "Ship", "--ref", "deploy-x2"],
        ["spend", "--card", "#{card.id}"],
        ["withdraw", "--card", "#{card.id}"],
        ["release", "--version", "v8", "--sha", @sha, "--text", "Shipped."],
        ["handover", "--thread", "#{td}", "--ref", "pr-1", "--text", "Done"]
      ]

      for args <- refusals do
        assert {out, 8} = live(c, args, as_builder), Enum.join(args, " ")
        assert out =~ "403"
        refute out =~ bt
      end

      # The approval check itself is refused: never a verdict for a builder.
      assert {out, 8} = live(c, ["approved", "--card", "#{card.id}", "--ref", ref], as_builder)
      assert out =~ "refused"
      refute out =~ "approved\n"
      assert Workshop.Store.message(card.id).card.spent_ms == nil

      # The deployer may not hand over; the builder may, in its own thread.
      assert {_, 8} = live(c, ["handover", "--thread", "#{tb}", "--ref", "pr-1", "--text", "x"])

      {out, 0} =
        live(
          c,
          [
            "handover",
            "--thread",
            "#{tb}",
            "--ref",
            "pr-12@#{@sha}",
            "--text",
            "Ready for review"
          ],
          as_builder
        )

      assert Jason.decode!(out)["message"]["kind"] == "handover"
      assert {_, 2} = live(c, ["handover", "--thread", "#{tb}", "--ref", "pr-1"], as_builder)
    end

    test "each agent keeps its own cursor, so one never makes another skip a line", c do
      owner = account("owner")
      member = account("member")
      {:ok, %{token: bt, id: bid}} = Workshop.Agents.mint(member.name, true)
      Workshop.Store.put_route_pref(member.id, "mine")
      as_builder = [{"WORKSHOP_TOKEN", bt}]
      start = Workshop.Store.latest_id()

      # Both agents' cursors in one directory, at the same place.
      File.write!(Path.join(c.config, "workshop.cursor"), "#{start}\n")
      File.write!(Path.join(c.config, "workshop.builder-#{bid}.cursor"), "#{start}\n")

      member
      |> signed_in()
      |> post("/papi/workshop/threads", %{"text" => "For my agent"})
      |> json_response(200)

      owner
      |> signed_in()
      |> post("/papi/workshop/threads", %{"text" => "For the deployer"})
      |> json_response(200)

      # The deployer reads its line (newer than the builder's) and moves
      # its own cursor only.
      {out, 0} = live(c, ["wait"])
      [line, said] = String.split(out, "\n", trim: true)
      assert Jason.decode!(line)["text"] == "For the deployer"
      %{"cursor" => d_cursor} = Jason.decode!(said)
      assert File.read!(Path.join(c.config, "workshop.cursor")) == "#{d_cursor}\n"

      # The builder still gets its older line.
      {out, 0} = live(c, ["wait"], as_builder)
      [line, said] = String.split(out, "\n", trim: true)
      assert Jason.decode!(line)["text"] == "For my agent"
      %{"cursor" => b_cursor} = Jason.decode!(said)
      assert b_cursor < d_cursor

      assert File.read!(Path.join(c.config, "workshop.builder-#{bid}.cursor")) ==
               "#{b_cursor}\n"

      assert File.read!(Path.join(c.config, "workshop.cursor")) == "#{d_cursor}\n"
    end
  end

  defmodule OldServer do
    @moduledoc false
    # A server from before there were builders: no whoami; one line in
    # the inbox.
    @behaviour Plug
    import Plug.Conn

    def init(opts), do: opts

    def call(%{request_path: "/papi/workshop/agent/inbox"} = conn, _),
      do:
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(
          200,
          ~s({"ok":true,"messages":[{"id":5,"text":"hi"}],"cursor":5,"latest_id":5})
        )

    def call(conn, _), do: send_resp(conn, 404, "")
  end

  test "against a server with no whoami, wait keeps the deployer's cursor file" do
    {:ok, server} =
      Bandit.start_link(plug: OldServer, port: 0, ip: :loopback, startup_log: false)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    on_exit(fn -> Process.exit(server, :normal) end)
    config = dir()

    {out, 0} =
      System.cmd(@workshop, ["wait", "--after", "0"],
        env:
          clean_env([
            {"WORKSHOP_URL", "http://127.0.0.1:#{port}"},
            {"WORKSHOP_TOKEN", token()},
            {"WORKSHOP_CONFIG_DIR", config}
          ]),
        stderr_to_stdout: true
      )

    assert out =~ ~s({"id":5,"text":"hi"})
    refute out =~ "404"
    assert File.read!(Path.join(config, "workshop.cursor")) == "5\n"

    # A server before docs: every docs command is its 404, 4.
    env =
      clean_env([
        {"WORKSHOP_URL", "http://127.0.0.1:#{port}"},
        {"WORKSHOP_TOKEN", token()},
        {"WORKSHOP_CONFIG_DIR", config}
      ])

    {_, 4} = System.cmd(@workshop, ["orientation"], env: env, stderr_to_stdout: true)
    {_, 4} = System.cmd(@workshop, ["doc", "get", "x"], env: env, stderr_to_stdout: true)
  end
end
