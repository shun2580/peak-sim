<?php

declare(strict_types=1);

namespace PeakSim\Runtime\Tests\Unit\Profiles;

use PDO;
use PeakSim\Runtime\Run\Classification;
use PeakSim\Runtime\Route\RequestCredentials;
use PHPUnit\Framework\TestCase;

/**
 * The profile for one real app (Koel), as data: no Docker and no Koel needed here. What it declares is checked for
 * shape and for what its own `after_generation` does to a small stand-in database. That the declarations are true of
 * Koel's real schema is checked by the Docker test beside this suite.
 */
final class KoelProfileTest extends TestCase
{
    private const FILE = __DIR__ . '/../../../profiles/koel.php';

    private const DATABASE = 'peak_sim_measure_0123456789ab_100';

    /** The run's shared app key, as bin/measure makes it (a synthetic one; the real one is made anew for each run). */
    private const APP_KEY = 'base64:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';

    private string|false $savedKey = false;

    protected function setUp(): void
    {
        $this->savedKey = getenv('PEAK_MEASURE_APP_KEY');
        putenv('PEAK_MEASURE_APP_KEY');
    }

    protected function tearDown(): void
    {
        putenv($this->savedKey === false ? 'PEAK_MEASURE_APP_KEY' : 'PEAK_MEASURE_APP_KEY=' . $this->savedKey);
    }

    /** Every key the profile may have. The first five are read by the driver today; the rest are described in the file. */
    private const KEYS = ['skip', 'rows', 'values', 'user', 'login_as', 'admin', 'reference_rows', 'role_permissions', 'fixups', 'arguments', 'unfillable', 'request_query', 'after_generation'];

    /** Why a route cannot be hit: the fixed vocabulary of the design. */
    private const REASONS = ['unfilled_param', 'unauthenticated', 'forbidden', 'not_found', 'signature_required', 'external_call_blocked', 'file_dependency', 'validation_422', 'rate_limited'];

    /** @return array<string, mixed> */
    private static function profile(): array
    {
        self::assertFileExists(self::FILE);
        $profile = (static fn (): mixed => require self::FILE)();
        self::assertIsArray($profile);

        return $profile;
    }

    public function test_the_file_says_it_is_app_knowledge_and_that_a_general_form_is_designed_apart(): void
    {
        $source = (string) file_get_contents(self::FILE);
        $head = substr($source, 0, (int) strpos($source, 'return ['));

        $this->assertStringContainsString('Koel', $head);
        $this->assertMatchesRegularExpression('/knowledge about (the|this) app/i', $head);
        $this->assertMatchesRegularExpression('/not (a|the) (judging )?rule/i', $head, 'the profile is knowledge, never a rule of judgement');
        $this->assertMatchesRegularExpression('/(general|generalis|generaliz)\w*.*(designed|design) (apart|separately)|(designed|design) (apart|separately).*(general)/is', $head, 'a permanent version designs the general form on its own');
    }

    public function test_it_has_no_absolute_path_user_name_or_secret(): void
    {
        $source = (string) file_get_contents(self::FILE);

        $this->assertSame(0, preg_match('~/home/|/Users/|/mnt/~', $source));
        $this->assertSame(0, preg_match('/(secret|token|api[_-]?key)\s*=>\s*[\'"][^\'"]{12,}/i', $source), 'no credential-looking value');
    }

    public function test_it_only_has_keys_that_are_described(): void
    {
        $this->assertSame([], array_values(array_diff(array_keys(self::profile()), self::KEYS)));
        foreach (['skip', 'rows', 'values', 'user', 'admin', 'reference_rows', 'fixups', 'arguments', 'unfillable', 'after_generation'] as $key) {
            $this->assertArrayHasKey($key, self::profile(), $key);
        }
    }

    public function test_the_generator_keys_are_in_the_form_the_generator_reads(): void
    {
        $p = self::profile();

        $this->assertSame(array_values(array_unique($p['skip'])), $p['skip'], 'no table twice');
        foreach ($p['skip'] as $table) {
            $this->assertMatchesRegularExpression('/^[a-z][a-z0-9_]*$/', $table);
        }
        foreach ($p['rows'] as $table => $n) {
            $this->assertIsString($table);
            $this->assertIsInt($n);
            $this->assertGreaterThanOrEqual(1, $n);
        }
        foreach ($p['values'] as $table => $columns) {
            $this->assertIsArray($columns, $table);
            foreach ($columns as $column => $value) {
                $this->assertTrue($value === null || is_scalar($value), "$table.$column is a constant");
            }
        }
    }

    public function test_the_tables_the_migrations_and_this_profile_fill_by_hand_are_left_to_them(): void
    {
        $skip = self::profile()['skip'];

        foreach (['roles', 'permissions', 'role_has_permissions', 'model_has_roles', 'model_has_permissions', 'settings', 'licenses'] as $table) {
            $this->assertContains($table, $skip, "a generated row in $table would only be noise (or wrong)");
        }
        $this->assertNotContains('users', $skip);
        $this->assertNotContains('songs', $skip);
    }

    public function test_one_default_organization_and_the_columns_that_cannot_hold_generated_text_are_empty(): void
    {
        $p = self::profile();

        $this->assertSame(1, $p['rows']['organizations'] ?? null, 'users are moved into the one default organization');
        foreach (['subsonic_api_key', 'subsonic_api_key_hash', 'two_factor_secret', 'two_factor_recovery_codes', 'invitation_token', 'invited_at', 'deletion_requested_at'] as $column) {
            $this->assertArrayHasKey($column, $p['values']['users'], $column);
            $this->assertNull($p['values']['users'][$column], "$column holds an encrypted or one-off value: NULL");
        }
    }

    public function test_the_columns_the_app_reads_as_data_hold_data_and_membership_means_ownership(): void
    {
        $values = self::profile()['values'];

        $this->assertSame('[]', $values['queue_states']['song_ids'], 'the app reads the queue as a JSON list; a generated word breaks the first page load');
        $this->assertSame('', $values['duplicate_uploads']['storage'], 'the app casts the storage column to an enum whose local case is the empty string; a generated word is not a case');
        $this->assertSame('owner', $values['playlist_user']['role'], 'a playlist listed for its user needs the user to be its owner');
        $this->assertSame(26, strlen(self::profile()['reference_rows'][0]['row']['id']), 'an organization key is 26 characters');
    }

    public function test_two_logins_are_declared_a_general_user_and_an_admin(): void
    {
        $p = self::profile();

        $this->assertSame('user', $p['user']['role']);
        $this->assertSame('admin', $p['admin']['role']);
        $this->assertNotSame($p['user']['id'], $p['admin']['id']);
        $this->assertNotSame($p['user']['email'], $p['admin']['email']);
        foreach (['user', 'admin'] as $who) {
            $this->assertIsInt($p[$who]['id']);
            $this->assertGreaterThanOrEqual(1, $p[$who]['id']);
            $this->assertMatchesRegularExpression('/^[a-z0-9.+-]+@[a-z0-9.-]+\.[a-z]+$/', $p[$who]['email']);
            $this->assertStringEndsWith('.invalid', $p[$who]['email'], 'a synthetic address that can reach no one');
        }
        $this->assertContains($p['login_as'] ?? 'user', ['user', 'admin'], 'login_as picks which of the two the first request uses');
    }

    public function test_the_reference_rows_cover_the_organization_the_roles_the_permissions_and_the_setting(): void
    {
        $rows = self::profile()['reference_rows'];

        $byTable = [];
        foreach ($rows as $entry) {
            $this->assertArrayHasKey('table', $entry);
            $this->assertNotSame([], $entry['match'], 'each entry says how to tell the row is already there');
            $this->assertNotSame([], $entry['row']);
            foreach ($entry['match'] as $column => $value) {
                $this->assertArrayHasKey($column, $entry['row'], 'the match is part of the row');
                $this->assertSame($value, $entry['row'][$column]);
            }
            $byTable[$entry['table']][] = $entry['row'];
        }

        $this->assertSame(['koel'], array_column($byTable['organizations'], 'slug'));
        $this->assertSame(['admin', 'manager', 'user', 'guest'], array_column($byTable['roles'], 'name'));
        $this->assertEqualsCanonicalizing(['manage settings', 'manage users', 'manage songs', 'manage radio stations', 'manage podcasts'], array_column($byTable['permissions'], 'name'));
        $this->assertSame(['media_path'], array_column($byTable['settings'], 'key'));
        $this->assertArrayNotHasKey('licenses', $byTable, 'the community edition has no licence row; checking one would call out');
    }

    public function test_each_role_lists_the_permissions_it_holds(): void
    {
        $perm = self::profile()['role_permissions'];

        $this->assertEqualsCanonicalizing(['manage settings', 'manage users', 'manage songs', 'manage radio stations', 'manage podcasts'], $perm['admin']);
        $this->assertEqualsCanonicalizing(['manage users', 'manage podcasts', 'manage songs', 'manage radio stations'], $perm['manager']);
        $this->assertSame([], $perm['user']);
    }

    public function test_the_fixups_are_single_updates_and_say_why(): void
    {
        $fixups = self::profile()['fixups'];

        $this->assertNotSame([], $fixups);
        foreach ($fixups as $fix) {
            $this->assertNotSame('', $fix['name']);
            $this->assertNotSame('', $fix['why']);
            $this->assertMatchesRegularExpression('/^UPDATE `?[a-z_]+`? SET /', $fix['sql']);
            $this->assertStringNotContainsString(';', $fix['sql'], 'one statement');
            $this->assertSame(0, preg_match('/\b(DROP|ALTER|TRUNCATE|CREATE|RENAME|GRANT|LOCK|COMMIT|BEGIN|DELETE)\b/i', $fix['sql']), 'a fixup cannot be a statement that commits or removes');
        }
        $this->assertContains('songs_are_not_episodes', array_column($fixups, 'name'));
    }

    public function test_arguments_say_where_a_value_comes_from_and_unfillable_gives_a_reason_from_the_vocabulary(): void
    {
        $p = self::profile();

        $this->assertNotSame([], $p['arguments']);
        foreach ($p['arguments'] as $param => $how) {
            $this->assertMatchesRegularExpression('/^[A-Za-z_]+$/', $param);
            $this->assertTrue(isset($how['table'], $how['column']) || array_key_exists('value', $how), "$param: a column of a table, or a literal value");
            $this->assertNotSame('', $how['why'], $param);
        }
        $this->assertNotSame([], $p['unfillable']);
        foreach ($p['unfillable'] as $what => $entry) {
            $this->assertContains($entry['reason'], self::REASONS, $what);
            $this->assertNotSame('', $entry['why'], $what);
        }
        $this->assertTrue(class_exists(Classification::class), 'the vocabulary is the design\'s, not a new one');
    }

    // ---- after_generation, on a stand-in database ------------------------------------------------------------------

    private static function standIn(): PDO
    {
        $pdo = new PDO('sqlite::memory:', null, null, [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
        $pdo->exec('CREATE TABLE organizations (id TEXT PRIMARY KEY, name TEXT, slug TEXT, created_at TEXT, updated_at TEXT)');
        $pdo->exec('CREATE TABLE roles (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, guard_name TEXT, created_at TEXT, updated_at TEXT)');
        $pdo->exec('CREATE TABLE permissions (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, guard_name TEXT, created_at TEXT, updated_at TEXT)');
        $pdo->exec('CREATE TABLE role_has_permissions (permission_id INTEGER, role_id INTEGER)');
        $pdo->exec('CREATE TABLE model_has_roles (role_id INTEGER, model_type TEXT, model_id INTEGER)');
        $pdo->exec('CREATE TABLE settings (id INTEGER PRIMARY KEY AUTOINCREMENT, organization_id TEXT, "key" TEXT, value TEXT)');
        $pdo->exec('CREATE TABLE users (id INTEGER PRIMARY KEY, organization_id TEXT, name TEXT, email TEXT, password TEXT, preferences TEXT, subsonic_api_key TEXT, subsonic_api_key_hash TEXT)');
        $pdo->exec('CREATE TABLE songs (id TEXT PRIMARY KEY, podcast_id TEXT, episode_guid TEXT, title TEXT)');
        // what the generator leaves behind: a user in a generated organization, songs that all look like episodes
        $pdo->exec("INSERT INTO organizations (id, name, slug) VALUES ('generated-org', 'organizations_name_1', 'organizations_slug_1')");
        foreach ([1, 2, 3] as $id) {
            $pdo->exec("INSERT INTO users (id, organization_id, name, email, password, preferences) VALUES ($id, 'generated-org', 'users_name_$id', 'users_email_$id', 'x', '{}')");
            $pdo->exec("INSERT INTO songs (id, podcast_id, episode_guid, title) VALUES ('s$id', 'p$id', 'g$id', 't$id')");
        }

        return $pdo;
    }

    /** @return array<string, mixed> */
    private static function apply(PDO $pdo): array
    {
        $summary = (self::profile()['after_generation'])($pdo, self::DATABASE);
        self::assertIsArray($summary);

        return $summary;
    }

    private static function scalar(PDO $pdo, string $sql): mixed
    {
        $value = $pdo->query($sql)->fetchColumn();

        return $value === false ? null : $value;
    }

    public function test_after_generation_adds_the_reference_rows_once_and_keeps_a_row_a_migration_made(): void
    {
        $pdo = self::standIn();
        $pdo->exec("INSERT INTO roles (name, guard_name) VALUES ('admin', 'api')"); // a migration made this one

        self::apply($pdo);
        self::apply($pdo);

        $this->assertSame(4, (int) self::scalar($pdo, 'SELECT COUNT(*) FROM roles'));
        $this->assertSame(1, (int) self::scalar($pdo, "SELECT COUNT(*) FROM roles WHERE name = 'admin'"));
        $this->assertSame(5, (int) self::scalar($pdo, 'SELECT COUNT(*) FROM permissions'));
        $this->assertSame(1, (int) self::scalar($pdo, "SELECT COUNT(*) FROM settings WHERE \"key\" = 'media_path'"));
        $this->assertSame(1, (int) self::scalar($pdo, "SELECT COUNT(*) FROM organizations WHERE slug = 'koel'"));
        $this->assertSame(5 + 4, (int) self::scalar($pdo, 'SELECT COUNT(*) FROM role_has_permissions'), 'admin 5 + manager 4, no duplicates after two runs');
    }

    public function test_after_generation_moves_both_logins_into_the_default_organization_and_gives_each_its_role(): void
    {
        $pdo = self::standIn();
        $p = self::profile();

        self::apply($pdo);

        $org = self::scalar($pdo, "SELECT id FROM organizations WHERE slug = 'koel'");
        foreach (['user' => 'user', 'admin' => 'admin'] as $who => $role) {
            $id = $p[$who]['id'];
            $this->assertSame($org, self::scalar($pdo, "SELECT organization_id FROM users WHERE id = $id"), $who);
            $this->assertSame($p[$who]['email'], self::scalar($pdo, "SELECT email FROM users WHERE id = $id"));
            $this->assertTrue(password_verify($p[$who]['password'], (string) self::scalar($pdo, "SELECT password FROM users WHERE id = $id")), "$who can log in with the declared password");
            $this->assertSame($role, self::scalar($pdo, "SELECT r.name FROM model_has_roles m JOIN roles r ON r.id = m.role_id WHERE m.model_id = $id AND m.model_type = 'App\\Models\\User'"), $who);
        }
        $this->assertSame(2, (int) self::scalar($pdo, 'SELECT COUNT(*) FROM model_has_roles'), 'only the two logins hold a role');
    }

    public function test_after_generation_runs_the_fixups_and_reports_what_each_changed(): void
    {
        $pdo = self::standIn();

        $summary = self::apply($pdo);

        $this->assertSame(0, (int) self::scalar($pdo, 'SELECT COUNT(*) FROM songs WHERE podcast_id IS NOT NULL OR episode_guid IS NOT NULL'));
        $this->assertSame(3, $summary['fixups']['songs_are_not_episodes']);
    }

    public function test_after_generation_refuses_a_connection_that_is_not_a_measurement_database(): void
    {
        $pdo = self::standIn();

        $this->expectException(\Throwable::class);
        $this->expectExceptionMessageMatches('/measurement database/i');
        (self::profile()['after_generation'])($pdo, 'app');
    }

    // ---- Subsonic: the two logins hold an API key the app accepts ---------------------------------------------------

    /** What Laravel's `encrypted` cast stores (Crypt::encryptString under AES-256-CBC), read back: null when it does not verify. */
    private static function decrypt(string $stored, string $appKey): ?string
    {
        $key = (string) base64_decode(substr($appKey, 7), true);
        $payload = json_decode((string) base64_decode($stored, true), true);
        if (!is_array($payload) || !isset($payload['iv'], $payload['value'], $payload['mac'])) {
            return null;
        }
        if (!hash_equals(hash_hmac('sha256', $payload['iv'] . $payload['value'], $key), $payload['mac'])) {
            return null;
        }
        $plain = openssl_decrypt($payload['value'], 'aes-256-cbc', $key, 0, (string) base64_decode($payload['iv'], true));
        if ($plain === false) {
            return null;
        }

        return $plain;
    }

    public function test_with_the_runs_app_key_each_login_gets_an_api_key_stored_encrypted_and_hashed_the_way_the_app_reads_it(): void
    {
        putenv('PEAK_MEASURE_APP_KEY=' . self::APP_KEY);
        $pdo = self::standIn();
        $p = self::profile();

        $summary = self::apply($pdo);

        $keys = [];
        foreach (['user', 'admin'] as $who) {
            $id = $p[$who]['id'];
            $stored = (string) self::scalar($pdo, "SELECT subsonic_api_key FROM users WHERE id = $id");
            $plain = self::decrypt($stored, self::APP_KEY);
            $this->assertNotNull($plain, "$who: the stored value is what the app's encrypted cast can read under the run's key");
            $this->assertNotSame('', $plain);
            $this->assertSame(
                hash_hmac('sha256', $plain, self::APP_KEY),
                self::scalar($pdo, "SELECT subsonic_api_key_hash FROM users WHERE id = $id"),
                "$who: the hash column is the HMAC the app looks a key up by (HMAC-SHA256 of the key under APP_KEY)",
            );
            $keys[$who] = $plain;
        }
        $this->assertNotSame($keys['user'], $keys['admin'], 'one key per login');
        $this->assertSame(2, $summary['subsonic']['api_keys']);
        $this->assertStringNotContainsString(self::APP_KEY, json_encode($summary), 'the summary never holds the app key');
        foreach ($keys as $plain) {
            $this->assertStringNotContainsString($plain, json_encode($summary), 'nor an api key');
        }
    }

    public function test_the_api_key_is_made_again_in_the_same_form_when_the_profile_is_applied_twice(): void
    {
        putenv('PEAK_MEASURE_APP_KEY=' . self::APP_KEY);
        $pdo = self::standIn();

        self::apply($pdo);
        self::apply($pdo);

        $this->assertSame(2, (int) self::scalar($pdo, 'SELECT COUNT(DISTINCT subsonic_api_key_hash) FROM users WHERE id IN (1, 2)'));
        $this->assertNotNull(self::decrypt((string) self::scalar($pdo, 'SELECT subsonic_api_key FROM users WHERE id = 1'), self::APP_KEY));
    }

    public function test_without_an_app_key_in_the_environment_no_api_key_is_made_and_the_summary_says_so(): void
    {
        $pdo = self::standIn();

        $summary = self::apply($pdo);

        $this->assertSame(0, $summary['subsonic']['api_keys']);
        $this->assertNull(self::scalar($pdo, 'SELECT subsonic_api_key FROM users WHERE id = 1'), 'a value nothing can decrypt is worse than none');
        $this->assertNull(self::scalar($pdo, 'SELECT subsonic_api_key_hash FROM users WHERE id = 1'));
        $this->assertSame(2, $summary['logins']['admin'], 'the rest of the profile is still applied');
    }

    public function test_a_malformed_app_key_is_refused_without_quoting_it(): void
    {
        putenv('PEAK_MEASURE_APP_KEY=base64:c2hvcnQ=');
        $pdo = self::standIn();

        try {
            self::apply($pdo);
            $this->fail('a key that is not 32 bytes must be refused');
        } catch (\Throwable $e) {
            $this->assertStringNotContainsString('c2hvcnQ', $e->getMessage());
        }
    }

    public function test_the_file_never_holds_an_app_key_and_reads_it_from_the_environment(): void
    {
        $source = (string) file_get_contents(self::FILE);

        $this->assertStringContainsString('PEAK_MEASURE_APP_KEY', $source);
        $this->assertSame(0, preg_match('/base64:[A-Za-z0-9+\/]{20,}/', $source), 'no key value in the file');
    }

    public function test_the_api_key_of_each_login_is_the_one_the_run_derives_from_its_app_key_so_the_sender_can_make_it_too(): void
    {
        putenv('PEAK_MEASURE_APP_KEY=' . self::APP_KEY);
        $pdo = self::standIn();
        $p = self::profile();

        self::apply($pdo);

        foreach (['user', 'admin'] as $who) {
            $id = $p[$who]['id'];
            $this->assertSame(
                RequestCredentials::derive(self::APP_KEY, 'subsonic', $id),
                self::decrypt((string) self::scalar($pdo, "SELECT subsonic_api_key FROM users WHERE id = $id"), self::APP_KEY),
                "$who: what is stored is what the sender derives, not a random value",
            );
        }
    }

    public function test_the_subsonic_routes_carry_the_login_and_its_derived_key_in_their_query_and_are_not_declared_unfillable(): void
    {
        $p = self::profile();

        $this->assertArrayNotHasKey('subsonic', $p['unfillable']);
        $this->assertSame(['uri_prefix' => ['rest/']], $p['request_query']['subsonic']['routes']);
        $this->assertSame(['u' => '{email}', 'apiKey' => '{key:subsonic}'], $p['request_query']['subsonic']['query']);
    }

    // ---- the routes the controller does not define -------------------------------------------------------------------

    public function test_the_head_says_how_many_routes_are_recorded_as_action_not_defined(): void
    {
        $source = (string) file_get_contents(self::FILE);
        $head = substr($source, 0, (int) strpos($source, '$when ='));

        $this->assertStringContainsString('action_not_defined', $head);
        $this->assertMatchesRegularExpression('/\b25\b/', $head, 'the machine count: 25 routes');
        $this->assertMatchesRegularExpression('/\b3\b.*\b22\b|\b22\b.*\b3\b/s', $head, '3 without arguments and 22 with');
    }

    public function test_arguments_only_the_missing_operations_needed_are_not_declared_and_one_that_existing_routes_use_is_kept(): void
    {
        $arguments = self::profile()['arguments'];

        foreach (['album', 'artist', 'song', 'playlist', 'station'] as $dead) {
            $this->assertArrayNotHasKey($dead, $arguments, "$dead was needed only by routes to an operation the controller does not define");
        }
        foreach (['playlist_folder', 'genre', 'user'] as $kept) {
            $this->assertArrayHasKey($kept, $arguments, $kept);
        }
    }

    // ---- unfillable entries that name routes (the shape the argument resolver matches) -------------------------------

    /** The keys of an entry's `routes`: each all-must-match, a key's own list any-of. */
    private const ROUTE_KEYS = ['uri_prefix', 'middleware', 'action_prefix'];

    public function test_an_entry_without_params_names_the_routes_it_stops_so_that_it_is_not_dead_weight(): void
    {
        foreach (self::profile()['unfillable'] as $what => $entry) {
            if (($entry['params'] ?? []) !== []) {
                continue;
            }
            $this->assertArrayNotHasKey('params', $entry, "$what: an empty params list would make the entry about no parameter at all; a whole-route entry has none");
            $this->assertArrayHasKey('routes', $entry, "$what: an entry about a whole route says which routes");
        }
    }

    public function test_the_routes_of_an_entry_use_only_the_agreed_keys_and_plain_values(): void
    {
        $seen = 0;
        foreach (self::profile()['unfillable'] as $what => $entry) {
            foreach ($entry['routes'] ?? [] as $key => $values) {
                ++$seen;
                $this->assertContains($key, self::ROUTE_KEYS, "$what: $key");
                $this->assertIsList($values, "$what.$key");
                $this->assertNotSame([], $values, "$what.$key");
                foreach ($values as $value) {
                    $this->assertIsString($value);
                    $this->assertNotSame('', $value);
                }
            }
            if (isset($entry['routes']['uri_prefix'])) {
                foreach ($entry['routes']['uri_prefix'] as $prefix) {
                    $this->assertStringStartsNotWith('/', $prefix, "$what: a prefix of the route's uri without its leading slash");
                }
            }
            if (isset($entry['routes']['middleware'])) {
                foreach ($entry['routes']['middleware'] as $name) {
                    $this->assertStringNotContainsString(':', $name, "$what: a middleware by its name, without arguments");
                }
            }
        }
        $this->assertGreaterThan(0, $seen);
    }

    public function test_the_signed_email_confirmation_and_the_licence_name_their_routes_with_the_reason_that_fits(): void
    {
        $u = self::profile()['unfillable'];

        $this->assertSame(['uri_prefix' => ['api/email-change/confirm/'], 'middleware' => ['signed']], $u['email_change_confirm']['routes']);
        $this->assertSame('signature_required', $u['email_change_confirm']['reason']);

        $this->assertSame(['uri_prefix' => ['api/licenses/']], $u['license']['routes']);
        $this->assertSame('external_call_blocked', $u['license']['reason']);
    }
}
