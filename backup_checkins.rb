#!/usr/bin/env ruby

# Allows the script to work (i.e. load Bundler dependencies) even when run from
# a different working directory
Dir.chdir(File.dirname(File.realpath(__FILE__)))

require "rubygems"
require "bundler"

Bundler.require

require "fileutils"
require "cgi"
require "open3"
require "time"

# Runs git directly because the git gem's API differs across major versions
def run_git(repo, *args)
  out, status = Open3.capture2("git", "-C", repo.dir.to_s, "-c", "core.quotepath=false", *args)
  [out, status.success?]
end

def new_git_repo(repo)
  _, ok = run_git(repo, "rev-parse", "--verify", "--quiet", "HEAD")
  !ok
end

# Returns counts of porcelain status entries by category
def git_status_counts(repo)
  out, _ = run_git(repo, "status", "--porcelain", "--untracked-files=all")
  lines = out.lines
  {
    untracked: lines.count { |l| l.start_with?("??") },
    deleted: lines.count { |l| l[0, 2].include?("D") },
    changed: lines.count { |l| l[0, 2] =~ /[MRTU]/ },
    added: lines.count { |l| l.start_with?("A", " A") },
    total: lines.count,
  }
end

def git_repo_dirty(repo)
  git_status_counts(repo)[:total] > 0
end

######################### Execution ######################

no_commit = ARGV.delete("--no-commit")

backup_destination = ARGV.shift
if !backup_destination || !File.directory?(backup_destination) || !File.writable?(backup_destination)
  $stderr.puts "Backup destination must be a writable directory!"
  exit 1
end

git_dir = File.join(backup_destination, ".git")
git_repo = if !File.directory?(git_dir)
  puts "Git repository not present in backup destination; initializing"
  Git.init(backup_destination)
else
  Git.open(backup_destination)
end

# Fail if any pre-existing changes
if git_repo_dirty(git_repo)
  puts "Repo is not in a clean state!"
  exit(1)
end

begin
  puts "Backing up checkins..."
  exit_status = Open3.popen2e("./swarm_backup", "--output", backup_destination) do |input, out_and_err, wait_thr|
    out_and_err.each do |line|
      print(line)
    end

    wait_thr.value
  end
  unless exit_status.success?
    raise "Backup failed!"
  end

  # Refresh the index; this can fail, no big deal
  run_git(git_repo, "update-index", "--refresh")

  puts
  puts "Status:"
  if new_git_repo(git_repo)
    puts "(new repo, no status to show)"
  else
    counts = git_status_counts(git_repo)
    puts "New: #{counts[:untracked]}"
    puts "Changed: #{counts[:changed]}"
    puts "Deleted: #{counts[:deleted]}"
  end

  puts
  if git_repo_dirty(git_repo)
    if no_commit
      puts "Skipping commit and push; --no-commit flag given."
    else
      puts "Committing latest backup"
      git_repo.add(all: true)
      git_repo.commit("Backup")
      puts "Pushing changes"
      git_repo.push
    end
  else
    puts "No changes to commit."
  end

  puts
  puts "Backup completed!"

rescue StandardError => e
  run_git(git_repo, "reset", "--hard") unless new_git_repo(git_repo)
  run_git(git_repo, "clean", "-fd")
  $stderr.puts e
  $stderr.puts e.backtrace.join("\n")
  $stderr.puts "Reset repo to clean state."
  exit 1
end
