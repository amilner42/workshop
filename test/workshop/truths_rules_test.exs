defmodule Workshop.TruthsRulesTest do
  @moduledoc """
  The knowledge base's pure rules (docs/workshop.md, "Truths"): the
  content check (a table of what it must refuse and what it must pass),
  the words' limits, tags, the lifecycle, who may do what, and the one
  read rule for a truth an agent holds.
  """
  use ExUnit.Case, async: true

  alias Workshop.Truths

  @refused {:error,
            {:invalid, "truth_content", "Truths hold no secrets, emails, tokens or card refs."}}

  @hex40 "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b"
  @b64 "Zm9vYmFyQmF6UXV4MTIzNDU2Nzg5MGFiY2RlZmdoaWo="

  @must_refuse [
    "token=" <> @hex40,
    "secret: " <> @b64,
    "password=" <> @hex40,
    "DB_PASSWORD=Xk29vLq7Pz4mNw8rTc",
    "Send Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345",
    "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
    "AWS key AKIAIOSFODNN7EXAMPLE in use",
    "ghp_" <> String.duplicate("a1B2", 9),
    "gho_" <> String.duplicate("x", 36),
    "github_pat_" <> String.duplicate("Ab1_", 10),
    "OpenAI sk-" <> String.duplicate("q", 40),
    "postgres://user:realpass@host/db",
    "Clone https://bob:hunter2@git.example.com/repo.git",
    "-----BEGIN PRIVATE KEY----- then the key",
    "Shipped with deploy-" <> String.duplicate("ab12", 10),
    "Merged under merge-" <> String.duplicate("c", 64),
    "The token is wsa_" <> String.duplicate("Ab3_", 8),
    "Write to ann.smith@example.com when it breaks.",
    # Full-width and invisible disguises fold to what they hide.
    "ａｎｎ＠ｅｘａｍｐｌｅ．ｃｏｍ",
    "ann@exa\u200Dmple.com",
    "ann@exa\u034Fmple.com",
    # Standalone token shapes of well-known services.
    "Stripe sk_live_" <> String.duplicate("4eC39HqLyjWDarjtT1zdp7dc", 1),
    "test key sk_test_" <> "BQokikJOvBiI2HlWgH4olfQ2",
    "rk_live_" <> "51H8yXkLmNoPqRsTuVwXyZ01",
    "Slack xoxb-" <> "123456789012-1234567890123-AbCdEfGhIjKl",
    "xoxp-" <> "123456789012-abcdefABCDEF",
    "Google AIza" <> "SyD-9tSrke72PouQMnMX-a7eZSW0jkFMBWY",
    "npm_" <> "a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8",
    "glpat-" <> "xYz12AbCdEfGhIjKlMnOp",
    # A slash or a bracket inside a secret does not make it a path or a call.
    "aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    "token=abc/REALSECRETVALUE123456",
    "password=(S3cr3tV@lue9xQ2mLp7)",
    "Bearer wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    # An all-caps base32 secret is no environment variable's name.
    "totp_secret: JBSWY3DPEHPK3PXP",
    "to\uFE0Fken=" <> @hex40
  ]

  @must_pass [
    "Reset password: tap the link in the mail",
    "Fields: email, password: required",
    "The CSRF token: Phoenix puts it in a meta tag",
    "Session secret: lives in the host's secrets",
    "SECRET_KEY_BASE=<from the host's secrets>",
    "SECRET_KEY_BASE=... in .env",
    "api_key: read from ENV",
    "API key: read from ENV",
    "pwd: /srv/app",
    "run with --token=$WORKSHOP_TOKEN",
    "icon@2x.png",
    "logo@3x.webp",
    "Colours come from tokens, never literals.",
    "password reset flow",
    "max_tokens: 4096",
    "The deploy command is bin/deploy.",
    "A token is never printed; it lives in the env file.",
    "Tokens: never print them.",
    "Clone git@github.com:org/repo.git to start.",
    "Set FOO_TOKEN=<from vault> before running.",
    "API_KEY=${API_KEY} comes from the environment.",
    "Bearer tokens go in the header, never a URL.",
    "Mail goes from noreply@example.com; questions to support@example.com.",
    "Use API_KEY=abc123 in the local fake only.",
    "postgres://app:${DB_PASSWORD}@db/main",
    # Where something lives is not a secret.
    "The agent's token: WORKSHOP_AGENT_TOKEN in the env",
    "The API key: STRIPE_SECRET_KEY in the host's secrets",
    "Auth: MyAppWeb.Plugs.RequireOwner on every route",
    "auth: lib/my_app_web/plugs/auth.ex holds the check",
    "Session token: stored-in-a-signed-cookie",
    "token = Phoenix.Token.sign(conn, ...)",
    "password_hash: Bcrypt.hash_pwd_salt/1",
    "auth_url: https://accounts.example.com/o/oauth2/auth",
    "ssh deploy@app.example.com",
    "ssh -T git@github.com"
  ]

  describe "the content check" do
    test "refuses each of these" do
      for words <- @must_refuse do
        assert Truths.check_content(words) == @refused, words
      end
    end

    test "passes each of these" do
      for words <- @must_pass do
        assert Truths.check_content(words) == :ok, words
      end
    end

    test "reads a draft's line, use-when, body and tags, and folds before it reads" do
      ok = %{"line" => "L", "use_when" => "U", "tags" => ["x"]}
      assert {:ok, _} = Truths.check_draft(ok)

      for {key, value} <- [
            {"line", "a@b.co"},
            {"use_when", "token=" <> @hex40},
            {"body", "sk-" <> String.duplicate("z", 30)}
          ] do
        assert {:error, {:invalid, "truth_content", _}} =
                 Truths.check_draft(Map.put(ok, key, value))
      end

      assert Truths.fold("ｓｅｃｒｅｔ​=1") == "secret=1"
    end

    test "dispute, flag and retirement reasons, and pointer notes, are checked too" do
      assert {:error, {:invalid, "truth_content", _}} =
               Truths.check_dispute_reason("mail a@b.co", false)

      assert {:error, {:invalid, "truth_content", _}} =
               Truths.check_retire_reason("token=" <> @hex40)

      assert {:error, {:invalid, "truth_content", _}} = Truths.check_note("password: " <> @b64)
      assert {:ok, "Stale."} = Truths.check_dispute_reason("Stale.", false)
    end
  end

  describe "the words" do
    test "a line is one line of 1 to 200 characters; line breaks become spaces" do
      assert {:ok, "a b"} = Truths.check_line("  a\nb ", 200, "a line")
      assert {:error, "Give it a line."} = Truths.check_line("   ", 200, "a line")
      assert {:ok, _} = Truths.check_line(String.duplicate("é", 200), 200, "a line")

      assert {:error, "A line is 200 characters at most."} =
               Truths.check_line(String.duplicate("x", 201), 200, "a line")
    end

    test "a body is optional, up to 1,200 characters and 4,800 bytes" do
      assert {:ok, nil} = Truths.check_body(nil)
      assert {:ok, "a\nb"} = Truths.check_body("a\r\nb")
      assert {:ok, _} = Truths.check_body(String.duplicate("\u{1F600}", 1200))
      assert {:error, _} = Truths.check_body(String.duplicate("x", 1201))
    end

    test "tags: one to five lowercase labels, sorted, duplicates one" do
      assert {:ok, ["area:billing", "ui"]} = Truths.check_tags(["ui", "area:billing", "ui"])
      assert {:error, _} = Truths.check_tags([])
      assert {:error, _} = Truths.check_tags(~w(a b c d e f))
      assert {:error, _} = Truths.check_tags(["UI"])
      assert {:error, _} = Truths.check_tags([String.duplicate("a", 33)])
    end

    test "a correction thread's title carries no words: wrong-<id>" do
      assert Truths.correction_title(41) == "wrong-41"
    end
  end

  describe "the lifecycle and who may" do
    test "dispute or flag an active truth; keep a disputed one; replace or retire either" do
      assert Truths.may_leave?(:dispute, "active")
      assert Truths.may_leave?(:flag, "active")
      refute Truths.may_leave?(:dispute, "disputed")
      assert Truths.may_leave?(:keep, "disputed")

      for act <- [:replace, :retire] do
        assert Truths.may_leave?(act, "disputed")
        refute Truths.may_leave?(act, "retired")
      end
    end

    test "people: members confirm, dispute and dismiss; owners also pin, unpin, retire; keep the owner's or disputer's" do
      for act <- [:confirm, :dispute, :dismiss],
          do: assert(Truths.person_may?(act, "member", "m", nil))

      for act <- [:pin, :unpin, :retire], do: refute(Truths.person_may?(act, "member", "m", nil))
      for act <- [:pin, :unpin, :retire], do: assert(Truths.person_may?(act, "owner", "o", nil))
      assert Truths.person_may?(:keep, "member", "m", "m")
      refute Truths.person_may?(:keep, "member", "m", "x")
      assert Truths.person_may?(:keep, "owner", "o", "x")
    end

    test "agents: the deployer changes any truth; a builder only its own, never a pinned one" do
      deployer = %{kind: "deployer"}
      bo = %{kind: "builder", id: 3}
      refute Truths.agent_may_change?(bo, %{agent_id: 3, pinned: false, reviewed: true})
      # Fails closed: a map that does not say both is refused.
      refute Truths.agent_may_change?(bo, %{agent_id: 3, pinned: false})
      refute Truths.agent_may_change?(bo, %{agent_id: 3, reviewed: false})
      assert Truths.agent_may_change?(bo, %{agent_id: 3, pinned: false, reviewed: false})
      assert Truths.agent_may_change?(deployer, %{agent_id: 3, pinned: true})
      refute Truths.agent_may_change?(bo, %{agent_id: 3, pinned: true})
      refute Truths.agent_may_change?(bo, %{agent_id: nil, pinned: false})
      refute Truths.agent_may_change?(bo, %{agent_id: 4, pinned: false})
    end
  end

  describe "the read rule" do
    test "live; disputed only in its own correction thread; never ended" do
      assert Truths.agent_may_read?(%{state: "active"}, nil)
      disputed = %{state: "disputed", correction_thread_id: 7}
      refute Truths.agent_may_read?(disputed, nil)
      refute Truths.agent_may_read?(disputed, 8)
      assert Truths.agent_may_read?(disputed, 7)
      refute Truths.agent_may_read?(%{state: "retired", correction_thread_id: 7}, 7)
    end

    test "the SQL fragment is the same rule with no thread" do
      assert Workshop.Truths.Store.live_sql() == "t.state = 'active'"
    end
  end
end
