# Redmine FullTextSearch

## 2.0.6 - 2026-12-25

### Notes

  * `full_text_search:text:extract` extracts text of files in repositories too.
    It takes longer than before when no option is specified. See Improvements for details.

  * If you use a Subversion repository, run the following after updating this plugin.

    ```bash
    RAILS_ENV=production bin/rails full_text_search:synchronize
    RAILS_ENV=production bin/rails full_text_search:change:replay_directories
    RAILS_ENV=production bin/rails full_text_search:repository:synchronize
    ```

    * Files in a directory copied or moved from out of the sub path weren't registered.

    * Files with names such as `a%20b.txt` weren't registered.

    * Files in a deleted directory might be registered again by `full_text_search:synchronize`.

### Improvements

  * Improved `full_text_search:text:extract`.

    * Supported files in repositories. Previously, only text of attachments was extracted.

    * Added the `PROJECT` option to extract only text in the project.

    * Added the `YET_ONLY=1` option to extract only text that isn't extracted yet.

      * Reported by Kuniharu AKAHANE.

    * Added retries of text extraction when the ChupaText server fails temporarily.

      * Previously, all targets were marked as an extraction error when the ChupaText server was unavailable.

      * Now they are retried later in the background in the same way as `full_text_search:synchronize`.

      * The retries are lost when the task exits with the async adapter of Active Job. Use a persistent queue adapter such as Solid Queue.

    * Reduced memory usage.

  * Marked attachments whose files can't be read as an extraction error.

    * Previously, they kept waiting for extraction.

    * Run `full_text_search:text:extract` with `YET_ONLY=1` to mark existing ones.

  * `full_text_search:synchronize`: Improved the performance of registering issues.

    * Notes of an issue were processed twice. The second one only wrote the same data again.

    * Reported by Kuniharu AKAHANE.

  * `full_text_search:repository:synchronize`: Improved the performance by skipping registered files.

    * Files that are waiting for text extraction or failed it are still processed.

    * Use `full_text_search:target:reload` if you want to update attributes such as titles of registered files. Use `full_text_search:text:extract` if you want to extract their text again.

    * Reported by Kuniharu AKAHANE.

  * Reduced memory usage of processing repositories.

    * Reported by Kuniharu AKAHANE.

  * Improved the performance of registering issues without description, notes without comment and wiki pages without text.

    * Reported by Kuniharu AKAHANE.

### Fixed

  * Fixed that files in a directory copied or moved from out of the sub path weren't registered in Subversion.

    * Reported by Kuniharu AKAHANE.

  * Fixed that files with names such as `a%20b.txt` weren't registered in Subversion.

    * Names that include `%` followed by two hexadecimal digits were affected.

    * Reported by Kuniharu AKAHANE.

  * Fixed that `full_text_search:synchronize` registered files in a deleted directory again in Subversion.

  * Fixed that `full_text_search:synchronize` removed files in a directory that replaced another directory by move from the search targets in Subversion.

  * Fixed that a text extraction job failed when an error for a file with a non-ASCII name was logged.

    * Reported by Kuniharu AKAHANE.

### Thanks

  * Kuniharu AKAHANE

## 2.0.5 - 2026-12-18

### Notes

  * If you have a role that can view only issues of some trackers, run the following after updating this plugin.

    ```bash
    RAILS_ENV=production bin/rails full_text_search:target:reload TYPE=issue
    ```

    * Until it's done, attachments and custom field values of issues registered by older versions may not be shown in the search results for users with the role, even if the users can view them.

    * Text of attachments isn't extracted again.

### Improvements

  * Supported filtering attachments and custom field values of issues by tracker in the search results.

    * Run the command in Notes to filter existing data too.

### Fixed

  * Fixed that issues of other users were included in the search results even if the issues visibility of the role is "Issues created by or assigned to the user".

    * Notes, attachments and custom field values of the issues were also included.

    * Reported by Yuji Takada (MEGA WAVE INC.).

  * Fixed that issues of all trackers were included in the search results even if the role can view only issues of some trackers.

    * Notes, attachments and custom field values of the issues were also included.

    * Reported by Yuji Takada (MEGA WAVE INC.).

  * Fixed that values of a custom field visible only to specific roles were included in the search results in a project where the user doesn't have any of the roles, if the user has one of the roles in another project.

    * Reported by Yuji Takada (MEGA WAVE INC.).

  * Fixed that contents of files in repositories could be searched without the "Browse repository" permission.

    * The "View changesets" permission was checked instead. Users who have only the "Browse repository" permission can search files now.

  * Fixed that issues that the user can't view were shown in similar issues.

    * Reported by Yuji Takada (MEGA WAVE INC.).

  * Fixed that the number of search results shown in the tabs was wrong for types that aren't selected.

    * The number included data that the user can't view. Only the number was wrong. The data wasn't included in the search results.

    * The number didn't include private issues and private notes that the user can view.

  * Fixed that the "My projects" and "My bookmarks" search scopes were ignored.

    * All projects that the user can view were searched. With "My bookmarks" in a project, only the current project was searched.

  * Fixed an error when a record was deleted while `full_text_search:synchronize` was updating existing targets.

  * Fixed an error in `full_text_search:target:reload` when a target whose record was already deleted remained.

### Thanks

  * Yuji Takada (MEGA WAVE INC.)

## 2.0.4 - 2026-12-14

### Notes

  * ChupaText 1.3.8 or later is required. Redmine doesn't start with older ChupaText. Run the following after updating this plugin.

    ```bash
    bundle update chupa-text
    ```

  * If you use Mroonga 16.15 or later, you need to register `mroonga_command()` explicitly. See README for details.

  * Run the following to synchronize existing data after updating this plugin.

    ```bash
    RAILS_ENV=production bin/rails full_text_search:synchronize
    ```

    * Attachments of news and versions weren't synchronized.

  * If you use a Subversion repository, run the following after the above command.

    ```bash
    RAILS_ENV=production bin/rails full_text_search:repository:synchronize
    ```

    * Some files weren't synchronized correctly. For example, files in a repository with a sub path and files with XML special characters such as `&` in their names.

    * Synchronization failed with a unique key violation in some cases.

### Improvements

  * Dropped support for Redmine 6.0.

  * Dropped support for Ruby 3.2.

  * Supported RedMica 4.2.

  * Supported the "Files" search type.

    * Files in the "Files" tab of Redmine were included in "Projects" of the search results. They are shown in "Files" now.

  * Added an option to exclude extensions from text extraction in the plugin settings.

    * It's useful to skip files that you don't need to search such as `zip` and `mp4`.

  * Added retries of text extraction when the ChupaText server fails temporarily.

    * On a network error such as a connection error or a timeout, the text extraction job is run up to 3 times in total, 5 minutes apart. A target is marked as an extraction error only when the last attempt fails.

    * Text extracted right away, such as when an attachment is added or by `full_text_search:synchronize`, is also retried later in the background. `full_text_search:text:extract` doesn't retry.

    * It's not retried with the inline adapter of Active Job.

    * The retries are lost when the process exits with the async adapter of Active Job. The async adapter is the default in Redmine.

      * This includes the end of rake tasks such as `full_text_search:synchronize`.

      * Use a persistent queue adapter such as Solid Queue.

  * Changed the result of text extraction failures.

    * Previously, the text was empty on a ChupaText server failure. We couldn't distinguish it from a file whose text is really empty, so the target was treated as success. Now the target is marked as an extraction error.

    * Broken files such as CSV, XML and ZIP are also marked as an extraction error. If a file in an archive is broken, the text of the whole archive isn't extracted.

  * Lowered the priority of text extraction jobs enqueued by `full_text_search:synchronize`, `full_text_search:repository:synchronize` and `full_text_search:target:reload`.

    * It isn't applied with `UPSERT=later`.

  * Enqueued jobs for new records in bulk by `full_text_search:synchronize` with `UPSERT=later`.

    * It's faster with a queue adapter that supports bulk enqueue such as Solid Queue.

  * Improved the performance of updating and deleting search targets with partitioned PostgreSQL + PGroonga.

  * Stopped blocking other threads while listing repository entries, and limited the memory used by the repository entry cache.

  * Used Redmine's icons instead of Font Awesome.

    * Font Awesome was removed from this plugin.

### Fixed

  * Fixed that attachments of projects and versions were shown without the `view_files` permission.

  * Fixed that custom values of the project were included in the search results when searching in the project.

  * Fixed that attachments of news and versions weren't synchronized by `full_text_search:synchronize`.

  * Fixed an error when the same search was run again after a record was deleted with PostgreSQL + PGroonga.

    * Groonga's search result cache is disabled for it.

    * The cache is used only for the same search condition. Users search with various conditions. So disabling the cache should hardly affect performance.

  * Fixed an error with a unique key violation when a directory was moved and a file under it was changed in the same commit in Subversion.

  * Fixed an error when a record was deleted during `full_text_search:synchronize`.

  * Fixed that `full_text_search:repository:synchronize` might delete search targets of a repository when listing files in the repository failed.

  * Fixed synchronization of a Subversion repository with a sub path.

    * Files outside the sub path are ignored.

    * A repository URL with uppercase scheme or host is supported.

  * Fixed Subversion repositories with special characters.

    * File contents couldn't be read in a repository whose URL needs encoding such as spaces.

    * The sub path couldn't be detected in a repository whose URL needs encoding.

    * Files with XML special characters such as `&` in their names weren't synchronized.

### Thanks

  * Kuniharu AKAHANE

## 2.0.3 - 2026-10-13

### Notes

  * `redmine:plugins:migrate` is required.

    ```bash
    RAILS_ENV=production bin/rails redmine:plugins:migrate
    ```

    * It updates many records and recreates the search index, so it takes a long time on a large database.

  * If you use a Subversion repository, run the following after the migration.

    ```bash
    RAILS_ENV=production bin/rails full_text_search:synchronize
    RAILS_ENV=production bin/rails full_text_search:change:replay_directories
    RAILS_ENV=production bin/rails full_text_search:repository:synchronize
    ```

  * If you use PostgreSQL + PGroonga, `fts_targets` is partitioned by year by the migration.

    * It requires Groonga 16.1.1 or later and PGroonga 4.0.9 or later.
      If they are older, partitioning is skipped and this plugin works without it.
      Run the following after upgrading them.

      ```bash
      RAILS_ENV=production bin/rails full_text_search:partition:up
      ```

    * Run the following to revert it to a normal table.

      ```bash
      RAILS_ENV=production bin/rails full_text_search:partition:revert
      ```

### Improvements

  * Supported Redmine 7.0.

  * Supported RedMica 4.1.

  * Dropped support for Redmine 5.1.

  * Partitioned `fts_targets`, the table that this plugin uses for search, by year for PostgreSQL + PGroonga.

    * It requires Groonga 16.1.1 or later and PGroonga 4.0.9 or later.

    * The partition for a new year is created automatically.

  * Supported parallel search for partitioned PostgreSQL + PGroonga.

    * It requires Groonga 16.1.3 or later and PGroonga 4.1.0 or later.

    * The number of workers can be set in the plugin settings. It's disabled by default.

  * Included private issues in the search results.

    * As in Redmine's permission management, a private issue is included in the search results for the following users.

      * Its author.

      * Its assignee.

      * The users who have a role with the "all" issues visibility in its project.

      * The administrators.

  * Included private notes in the search results.

    * A private note is included in the search results for the following users.

      * Its author.

      * The users who have the "view private notes" permission.

      * The administrators.

    * A private note in a private issue isn't included for the author and the assignee of the issue.
      It's included only for the users who have a role with the "all" issues visibility in its project.

  * Supported drilldown by assignee.

  * Added `bin/benchmark` that measures the search speed.

  * Added semantic search.

    * This is an experimental feature.

    * Semantic search requires PostgreSQL + PGroonga and a dedicated index created via `bin/rails full_text_search:semantic:index:create`.

### Fixed

  * Fixed attachment search results to show the correct title.

  * Fixed an error when removing a tag added by Wiki Extensions.

  * Fixed the attachments not being moved when a wiki page moves to another project.

  * Fixed the directory operations in Subversion not being reflected.

    * When a directory was moved, renamed or deleted, the targets of the files under it kept the old path. They were never updated nor removed, so the search results pointed at the path before the operation.

    * Run the commands in "Notes" to fix the existing records.

## 2.0.2 - 2025-09-29

### Improvements

  * Supported Redmine 6.0 and Remine 6.1.

  * Changed to use the last update time in the issue notes, in Remine 6.0 and later.

    * Since Remine 6.0 added the last update time to the issue notes, this plugin also uses it.

  * Improved the import of repository changes.

  * Dropped support for Redmine 5.0.

  * Dropped support for end-of-life Ruby versions.

    * For Redmine 5.1: Ruby 2.7, 3.0, 3.1.

    * For Redmine 6.0: Ruby 3.1.

### Fixed

  * The status of issues's comment is corrected.

    * The status was set at the time the comment was added, and differed from the actual issue status.

  * Fixed property labels not matching language settings when editing issues.

  * Fixed garbled text in Wiki snippets in search results.

  * Shorten the text of the repository change history.

    * This only impacts MySQL.

    * This is due to the size limit of MySQL TEXT.

### Thanks

  * asyahanaicsp

## 2.0.1 - 2024-05-27

### Improvements

  * Supported specifying update targets in `full_text_search:target:reload`.

## 2.0.0 - 2024-05-27

### Improvements

  * Dropped support for Redmine 4.

  * Wiki Extensions plugin tag data to be synchronized with `full_text_search:synchronize`.

### Fixed

  * Suppress errors when plugins use `Attachment`.

    * Skipped because of unknown `container_type` causing an error.

  * Fixed an error in Wiki Extensions plugin tag import.

## 1.0.4 - 2024-05-16

Because it has been a long time since the last release, please excuse this list of commit logs.

  * Search by tags in Wiki Extensions (#137)
  * Support Redmine v5.1 (#123)
  * Enable sort function by registered time on the search page (#119)
  * Add support for Redmine X UX plugin (#112)
  * Add missing icon classes for search options (#110)
  * Add support for destroying a custom field (#109)
  * project custom_field: fix a bug that orphan custom values may be remained
  * issue custom_field: fix a bug that orphan custom values may be remained
  * Drop support for Redmine 4.1
  * Add support for redmica_s3
  * Add support for Redmine 5.0
  * Drop support for Redmine 4.0
  * mroogna: fix Mroonga version check
  * Use ActiveModel::Type::Value
  * Use Int64 for fts_targets.tag_ids
  * Add an option whether include `search_id` and `search_n` in URL. (#88)
  * Fix a bug that project related targets aren't found for normal users

## 1.0.3 - 2019-08-23

### Improvements

  * Dropped support for Redmine 3.

  * Changed to use separated job queue.

  * Changed to use job for real time update.

  * Decreased priority for batch upsert jobs.

  * Discarded "record not found" jobs immediately.

  * Improved the number of records in tabs.
    [GitHub#69][Reported by ryouma-nagare]

  * Added support for query expansion.

### Fixed

  * Fixed a bug that search result order labels are missing.
    [GitHub#68][Reported by ryouma-nagare]

  * Fixed a bug that link URL for "change" is wrong.
    [Reported by Shimadzu Corporation]

  * Fixed a bug that pagination is broken.
    [GitHub#70][Reported by a9zawa]

  * Fixed a bug that extracted text that includes null character can't
    be inserted.
    [GitHub#71][Reported by a9zawa]

### Thanks

  * ryouma-nagare

  * Shimadzu Corporation

  * a9zawa

## 1.0.2 - 2019-07-09

### Improvements

  * Improved search UI.

  * Improved performance.

  * Made similar issue search optional.

  * Removed archived projects from search targets.

  * Changed task name to `full_text_search:truncate` from
    `full_text_search:destroy`.

  * Changed to use low priority for jobs.

### Fixed

  * `indexing`: Fixed a bug that sub path content in Subversion
    repository can't be processed.

  * Fixed wrong drilldown count.

  * Fixed a bug that it doesn't work with PGroonga.
    [GitHub#66][Reported by ryouma-nagare]

  * Fixed a bug that uninstalling is failed.
    [GitHub#67][Reported by ryouma-nagare]

### Thanks

  * ryouma-nagare

## 1.0.1 - 2019-06-13

### Improvements

  * `indexing`: Added more unexpected case check.

  * `indexing`: Reduced synchronize targets.

  * `analyze-log`: Added support for reporting summary.

  * `mroonga`: Changed to use Zstandard.

  * `mroonga`: Changed to use `NormalizerNFKC121`.

  * `indexing`: Improved support for text extraction timeout.

## 1.0.0 - 2019-06-10

The first major release!

### Improvements

  * Reconstructed search UI.

  * Added support for full text search against repository contents.

  * Required Groonga 9.0.1 or later.

  * Required PGroonga 2.2.0 or later.

## 0.8.1 - 2019-03-29

Wiki related bug fix release of 0.8.1.

### Fixes

  * Fixed a Wiki page index bug.

## 0.8.0 - 2019-03-29

Redmine 4.0 support and attachment content search support release.

### Improvements

  * Resolved plugin conflict.
    [GitHub#55][Reported by yassan][Looked into by Akiko Takano]
    [GitHub#57][Reported by yassan]

  * Added support for installing to not `plugins/full_text_search`
    directory.
    [GitHub#58][Reported by Olexandr Minzak]

  * Added support for Redmine 4.0.

  * Added support for attachment content search.

### Fixes

  * [Similar issue search]
    Fixed a bug that garbage record is created on error

  * Fixed broken links for messages in search result page.
    [GitHub#59][Patch by Tatsuya Saito]

  * Fixed a bug that custom field search shows issues in other
    projects.
    [GitHub#60][Patch by Tatsuya Saito]

  * Fixed a bug that garbage string is shown on no snippet record.

  * Fixed a migration bug for custom values.
    [GitHub#62][Reported by Okojo]

### Thanks

  * yassan

  * Akiko Takano

  * Olexandr Minzak

  * Tatsuya Saito

  * Okojo

## 0.7.3 - 2018-06-25

Bug fix release for 0.7.2

* Search attachments by default
* Display search options by default
* Fix bug that single quotes in query causes an internal server error #50

## 0.7.2 - 2018-03-20

Bug fix release for 0.7.1.

* Fix bug that handle original_type for CustomValue and WikiPage properly #48

## 0.7.1 - 2018-03-12

Fix bugs as following

* Add missing parenthesis to search result same as Redmine
* Ensure removing existing records before copying data in migration
* Display `original_updated_on` in search result if `original_type` is Issue
* Sort search result properly when sort by updated_on
* Handle normalized `original_type` properly when backend is PGroonga

## 0.7.0 - 2017-11-22

Squash migrations to use PGroonga 2.x by default and drop PGroonga 1.x support.
Also drop Mroonga 7.04 or earlier support.

How to upgrade from 0.6.3 or earlier.

1. Stop your Redmine
1. Backup your database
1. Upgrade to 0.6.3
1. Rollback all migrations: `bin/rake redmine:plugins:migrate RAILS_ENV=production NAME=full_text_search VERSION=0`
   * You can not rollback all migrations using 0.6.2 or earlier
1. Upgrade to 0.7.0 and apply all migrations `bin/rake redmine:plugins:migrate RAILS_ENV=production NAME=full_text_search`
1. Restart your Redmine

## 0.6.3 - 2017-09-11

Fix migration related errors. We can reset migration.
Fix callback error for Changeset.

## 0.6.2 - 2017-08-28

Fix a bug that non-admin user cannot search issues.

## 0.6.1 - 2017-08-28

Fix migration errors. See #36

## 0.6.0 - 2017-08-23

Add the feature to display similar issues on a issue page.
This version is compatible with 0.5.0.

This version supports Redmine 3.4.x.

## 0.5.0 - 2017-08-04

Totally rewrite to use Groonga features such as drilldown and so on.
This version is not compatible with 0.4.x or earlier.

This version supports Redmine 3.4.x.

You can upgrade this plugin by following sequence:

1. Stop your Redmine
1. Back up your database
1. Install new version of this plugin under plugins directory
1. Run `bundle install`
1. Run `bin/rake redmine:plugins:migrate RAILS_ENV=production`
1. Restart your Redmine

