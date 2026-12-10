class Parlance < Formula
  desc "Rewrite prompts and explain coding agents' output"
  homepage "https://github.com/zjlgdx/parlance"
  # Template: after releasing, replace both lines with the two in release.yml's job summary.
  url "https://github.com/zjlgdx/parlance/releases/download/vREPLACE_WITH_VERSION/pl-REPLACE_WITH_VERSION-macos-universal.tar.gz"
  sha256 "REPLACE_WITH_SHA256_FROM_RELEASE_SUMMARY"
  license "GPL-3.0-or-later"

  depends_on macos: :sonoma

  deny_network_access!

  def install
    bin.install "pl"
    generate_completions_from_executable(bin/"pl", "--generate-completion-script")
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/pl --version").strip
  end
end
