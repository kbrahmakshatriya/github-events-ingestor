require "rails_helper"

RSpec.describe Ingestion::EventNormalizer do
  subject(:result) { described_class.call(payload) }

  context "with a well-formed PushEvent" do
    let(:payload) { build_push_event_payload(id: 123, repo_name: "rails/rails") }

    it "extracts the queryable columns" do
      expect(result).to be_ok
      expect(result.attributes).to include(
        github_event_id: 123, push_id: 99, ref: "refs/heads/main",
        head_sha: "a" * 40, before_sha: "b" * 40, repository_id: 2, actor_id: 1
      )
    end

    it "maps repo.name to full_name -- it is the FULL owner/name, not the short name" do
      expect(result.attributes[:repository_attributes][:full_name]).to eq("rails/rails")
    end

    it "leaves commit counts nil: the public feed dropped them on 2025-10-07" do
      expect(result.attributes[:commit_count]).to be_nil
    end
  end

  it "populates commit counts from a legacy (pre-2025-10-07) payload" do
    legacy = build_push_event_payload(id: 1, extra: { "payload" => { "size" => 3, "distinct_size" => 2 } })
    expect(described_class.call(legacy).attributes).to include(commit_count: 3, distinct_commit_count: 2)
  end

  it "ignores unknown future fields rather than failing -- schema drift must not break ingestion" do
    drifted = build_push_event_payload(id: 2, extra: { "brand_new_field" => { "x" => 1 } })
    expect(described_class.call(drifted)).to be_ok
  end

  describe "rejections" do
    {
      "payload_not_a_hash" => { "payload" => "nope" },
      "missing_ref"        => { "payload" => { "ref" => nil } },
      "missing_head"       => { "payload" => { "head" => nil } },
      "missing_actor"      => { "actor" => nil },
      "missing_repo"       => { "repo" => nil }
    }.each do |reason, override|
      it "rejects with #{reason}" do
        r = described_class.call(build_push_event_payload(id: 9).deep_merge(override))
        expect(r).not_to be_ok
        expect(r.reason).to eq(reason)
      end
    end

    it "rejects a non-numeric event id" do
      r = described_class.call(build_push_event_payload(id: 1).merge("id" => "abc"))
      expect(r.reason).to eq("missing_or_non_numeric_event_id")
    end

    it "rejects an absurd head but ACCEPTS an unexpected-but-plausible one" do
      long = build_push_event_payload(id: 3, head: "x" * 100)
      expect(described_class.call(long).reason).to eq("head_too_long")
      short = build_push_event_payload(id: 4, head: "abc123")
      expect(described_class.call(short)).to be_ok
    end

    it "classifies non-Push types separately from malformed data" do
      r = described_class.call(build_push_event_payload(id: 5, type: "WatchEvent"))
      expect(r.reason).to eq("not_a_push_event")
    end

    it "does not raise on a non-Hash event" do
      expect(described_class.call("garbage").reason).to eq("event_not_a_hash")
    end
  end
end
