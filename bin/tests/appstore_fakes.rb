require "json"
require "ostruct"
$LOADED_FEATURES.concat(["pilot.rb", "pilot/options.rb", "fastlane_core/build_watcher.rb"])
$events = []
$scenario = ENV.fetch("APPSTORE_SCENARIO", "new")
$notes = "Fixed playback"

module FastlaneCore
  module UI
    def self.user_error!(message); raise message; end
    def self.message(message); $events << ["message", message]; end
    def self.success(message); $events << ["success", message]; end
  end
end

class FakeLocalization
  attr_accessor :whats_new
  attr_reader :description
  def initialize(notes)
    @whats_new = notes
    @description = "Existing description and screenshots"
  end
  def update(attributes:)
    raise "Unexpected metadata edit" unless attributes.keys == [:whatsNew]
    $events << ["write_notes", attributes]
    @whats_new = attributes[:whatsNew] unless $scenario == "notes_not_saved"
  end
end

class FakeVersion
  attr_accessor :id, :version_string, :app_version_state, :release_type, :build, :localizations
  def initialize(id, number, state)
    @id, @version_string, @app_version_state = id, number, state
    @release_type = "AFTER_APPROVAL"
    @localizations = [FakeLocalization.new("Old notes"), FakeLocalization.new("Old notes")]
  end
  def get_app_store_version_localizations
    localizations
  end
  def update(attributes:)
    if attributes.keys == [:versionString]
      $events << ["write_version", id, attributes[:versionString]]
      unless $scenario == "replace_rename_not_saved"
        @version_string = attributes[:versionString]
        $target = self
      end
      if $scenario == "replace_rename_response_lost" && !$lost
        $lost = true
        raise "Replacement response lost"
      end
      return
    end
    raise "Unexpected version edit" unless attributes.keys == [:releaseType]
    $events << ["write_release_type", attributes]
    @release_type = attributes[:releaseType] unless $scenario == "release_not_saved"
  end
  def select_build(build_id:)
    $events << ["write_build", build_id]
    @build = $builds.find { |candidate| candidate.id == build_id } unless %w[build_not_saved replace_detach_not_saved].include?($scenario)
    if build_id.nil? && $scenario == "replace_detach_response_lost" && !$lost
      $lost = true
      raise "Replacement response lost"
    end
  end
end

class FakeReview
  attr_accessor :id, :state, :items
  def initialize
    @id, @state, @items = "review-id", "READY_FOR_REVIEW", []
  end
  def add_app_store_version_to_review_items(app_store_version_id:)
    $events << ["write_review_item", app_store_version_id]
    @items = [OpenStruct.new(app_store_version: $target)]
    $target.app_version_state = "READY_FOR_REVIEW"
  end
  def cancel_submission
    $events << ["write_cancel", id]
    raise "Cancellation failed" if $scenario == "replace_cancel_failed"
    @state = "CANCELING"
    if $scenario == "replace_cancel_response_lost" && !$lost
      $lost = true
      raise "Replacement response lost"
    end
  end
  def submit_for_review
    $events << ["write_submit"]
    unless $scenario == "unconfirmed"
      @state = "WAITING_FOR_REVIEW"
      $target.app_version_state = "WAITING_FOR_REVIEW"
    end
    if $scenario == "response_lost" && !$lost
      $lost = true
      raise "Submission response lost"
    end
  end
end

class FakeApp
  def id; "app-id"; end
  def primary_locale; "en-US"; end
  def get_app_store_versions(**options)
    $events << ["versions", options]
    $versions
  end
  def get_review_submissions(**options)
    $events << ["reviews", options]
    $reviews.select { |review| options.fetch(:filter).fetch(:state).split(",").include?(review.state) }
  end
  def create_review_submission(platform:)
    $events << ["write_create_review", platform]
    review = FakeReview.new
    $reviews << review
    review
  end
  def get_beta_groups(filter:)
    $events << ["beta_groups", filter]
    [OpenStruct.new(id: "everyone-id", name: "Everyone", is_internal_group: false)]
  end
end

module FastlaneCore
  class Interface
    class FastlaneCrash < StandardError; end
  end

  class BuildWatcher
    def self.wait_for_build_processing_to_be_complete(**options)
      $events << ["wait", options]
      if $scenario == "timeout"
        raise Interface::FastlaneCrash, "FastlaneCore::BuildWatcher exceeded the '#{options[:timeout_duration]}' seconds, Stopping now!"
      end
      build = $builds.find { |candidate| candidate.version == options[:build_version] }
      raise "Processing timed out" unless build
      build = $builds.last if $scenario == "wrong_build"
      build.processing_state = "VALID" if build.processing_state == "PROCESSING"
      build
    end
  end

  class Configuration
    def self.create(_options, values); values; end
  end
end
module Pilot
  class Options
    def self.available_options; []; end
  end
  class BuildManager
    def start(config); $events << ["login", config]; end
    def app; FakeApp.new; end
  end
end
module Spaceship
  class ConnectAPI
    class << self
      attr_accessor :token
      def get_build(build_id:)
        $events << ["audience", build_id]
        audience = $scenario == "internal_only" ? "INTERNAL_ONLY" : "APP_STORE_ELIGIBLE"
        OpenStruct.new(body: { "data" => { "attributes" => { "buildAudienceType" => audience } } })
      end
      # TestFlight builds in Everyone, newest first, as APPSTORE_TESTFLIGHT describes them.
      def get_builds(filter:, includes:, sort:, limit:)
        $events << ["testflight_builds", { filter: filter, includes: includes, sort: sort, limit: limit }]
        build = lambda do |number, state, submitted = true|
          OpenStruct.new(version: number, app_version: "1.1", build_beta_detail: OpenStruct.new(external_build_state: state),
                         pre_release_version: OpenStruct.new(platform: "IOS"),
                         beta_app_review_submission: submitted ? OpenStruct.new(id: "submission-#{number}") : nil)
        end
        builds = { "pending" => [build.call("599", "WAITING_FOR_BETA_REVIEW"), build.call("598", "IN_BETA_TESTING")],
                   "current" => [build.call("598", "IN_BETA_TESTING")],
                   "unsubmitted" => [build.call("599", "READY_FOR_BETA_SUBMISSION", false)],
                   "none" => [] }.fetch(ENV.fetch("APPSTORE_TESTFLIGHT", "pending"))
        included = [{ "type" => "betaAppReviewSubmissions", "id" => "submission-599",
                      "attributes" => { "submittedDate" => "2026-12-13T05:15:00Z" } }]
        page = OpenStruct.new(to_models: builds, body: { "included" => included })
        page.define_singleton_method(:next_page) { nil }
        page
      end
      def post_app_store_version(app_id:, attributes:)
        $events << ["write_create_version", app_id, attributes]
        $target = FakeVersion.new("target-id", attributes[:versionString], "PREPARE_FOR_SUBMISSION")
        $versions << $target
        [$target]
      end
    end
    class Token
      def self.create(**options); $events << ["token", options]; :token; end
    end
    class Build
      def self.all(**options)
        $events << ["builds", options]
        builds = options[:build_number] ? $builds.select { |build| build.version == options[:build_number] } : $builds
        options[:platform] ? builds.select { |build| build.platform == options[:platform] } : builds
      end
    end
    class AppStoreVersion
      def self.get(app_store_version_id:, **options)
        $events << ["readback", app_store_version_id, options]
        $versions.find { |version| version.id == app_store_version_id }
      end
    end
    class ReviewSubmission
      def self.get(review_submission_id:, **options)
        $events << ["review_readback", review_submission_id]
        review = $reviews.find { |candidate| candidate.id == review_submission_id }
        if review.state == "CANCELING" && $scenario != "replace_cancel_timeout"
          $cancel_reads = ($cancel_reads || 0) + 1
          if $cancel_reads >= 2
            review.state = "COMPLETE"
            $old.app_version_state = "DEVELOPER_REJECTED"
            $old.version_string = "9.0" if $scenario == "replace_version_changed"
          end
        end
        review
      end
    end
    class ReviewSubmissionItem
      def self.all(review_submission_id:, includes:)
        $events << ["items", review_submission_id, includes]
        $reviews.find { |review| review.id == review_submission_id }.items
      end
    end
  end
end

def make_build(number, state = "VALID")
  OpenStruct.new(id: "build-#{number}", version: number, app_version: "1.1", platform: "IOS", app_id: "app-id",
                 processing_state: state, expired: false, uses_non_exempt_encryption: false, missing_export_compliance?: false)
end
$builds = [make_build("570", "PROCESSING"), make_build("569"), make_build("568")]
$versions = [FakeVersion.new("live-id", "1.0", "READY_FOR_DISTRIBUTION")]
$reviews = []
$target = nil
unless $scenario.start_with?("replace_") || %w[new status no_build processing internal_only compliance wrong_version wrong_app response_lost].include?($scenario)
  $target = FakeVersion.new("target-id", "1.1", "PREPARE_FOR_SUBMISSION")
  $target.release_type = "MANUAL"
  $versions << $target
end
case $scenario
when "no_build" then $builds = []
when "processing" then $builds = [make_build("570", "PROCESSING")]
when "expired" then $builds.each { |build| build.expired = true }
when "compliance" then $builds[1].uses_non_exempt_encryption = nil
when "wrong_version" then $builds[1].app_version = "2.0"
when "wrong_app" then $builds[1].app_id = "other-app"
when "conflicting_version" then $versions << FakeVersion.new("other-id", "2.0", "PREPARE_FOR_SUBMISSION")
when "draft_other_items", "draft_resume"
  review = FakeReview.new
  reference = $scenario == "draft_resume" ? $target : OpenStruct.new(id: "other-version")
  review.items = [OpenStruct.new(app_store_version: reference)]
  $reviews << review
  if $scenario == "draft_resume"
    $target.app_version_state = "READY_FOR_REVIEW"
    $target.build = $builds[1]
    $target.release_type = "AFTER_APPROVAL"
    $target.localizations.each { |localization| localization.whats_new = $notes }
  end
when "already_submitted", "queued_different_build", "queued_different_notes"
  $target.app_version_state = "WAITING_FOR_REVIEW"
  $target.release_type = "AFTER_APPROVAL"
  $target.build = $scenario == "queued_different_build" ? $builds[2] : $builds[1]
  $target.localizations.each { |localization| localization.whats_new = $notes } unless $scenario == "queued_different_notes"
  review = FakeReview.new
  review.state = "WAITING_FOR_REVIEW"
  $reviews << review
end

if $scenario.start_with?("replace_")
  $builds.each { |build| build.app_version = "1.2" }
  $old = FakeVersion.new("old-id", "1.1", ENV.fetch("APPSTORE_OLD_STATE", "WAITING_FOR_REVIEW"))
  $old.build = make_build("567")
  $old.build.app_version = "1.1"
  $versions << $old
  review = FakeReview.new
  review.id = "old-review"
  review.state = "WAITING_FOR_REVIEW"
  review.items = [OpenStruct.new(app_store_version: $old)]
  $reviews << review
  case $scenario
  when "replace_draft", "replace_cancelled"
    $reviews = []
    $old.app_version_state = $scenario == "replace_draft" ? "PREPARE_FOR_SUBMISSION" : "DEVELOPER_REJECTED"
  when "replace_ready"
    $old.app_version_state = review.state = "READY_FOR_REVIEW"
  when "replace_in_review"
    $old.app_version_state = review.state = "IN_REVIEW"
  when "replace_canceling" then review.state = "CANCELING"
  when "replace_missing_review" then $reviews = []
  when "replace_other_items" then review.items << OpenStruct.new(app_store_version: nil)
  when "replace_wrong_item" then review.items = [OpenStruct.new(app_store_version: OpenStruct.new(id: "unrelated"))]
  when "replace_multiple_reviews" then $reviews << FakeReview.new
  when "replace_multiple_versions" then $versions << FakeVersion.new("another-id", "1.0.2", "PREPARE_FOR_SUBMISSION")
  when "replace_existing_target" then $versions << FakeVersion.new("target-id", "1.2", "PREPARE_FOR_SUBMISSION")
  when "replace_newer" then $old.version_string = "1.3"
  when "replace_bad_build" then $builds[1].expired = true
  end
end

if $scenario.start_with?("base")
  $versions.first.build = make_build("581")
  $versions.first.build = nil if $scenario == "base_no_build"
  $versions.first.app_version_state = "REPLACED_WITH_NEW_VERSION" if $scenario == "base_none"
  older = FakeVersion.new("older-live-id", "0.9", $scenario == "base_none" ? "REPLACED_WITH_NEW_VERSION" : "READY_FOR_DISTRIBUTION")
  older.build = make_build("500")
  $versions.unshift(older)
end

begin
  load ARGV.fetch(0)
  PodHavenAppStore.define_singleton_method(:sleep) { |seconds| $events << ["sleep", seconds] }
  build = ENV.fetch("APPSTORE_BUILD", "569")
  options = { mode: ENV.fetch("APPSTORE_MODE", "submit"), version: $scenario.start_with?("replace_") ? "1.2" : "1.1",
              build: build.empty? ? nil : build }
  if $scenario == "response_lost" || $scenario.end_with?("_response_lost")
    begin
      PodHavenAppStore.run(options)
    rescue StandardError => error
      raise unless ["Submission response lost", "Replacement response lost"].include?(error.message)
    end
    PodHavenAppStore.run(options.merge(mode: "preflight"))
  end
  PodHavenAppStore.run(options)
  raise "Description changed" unless $versions.all? { |version| version.localizations.all? { |locale| locale.description == "Existing description and screenshots" } }
rescue StandardError => error
  warn error.message
  exit 1
ensure
  puts JSON.generate($events)
end
