<?php

declare(strict_types=1);

/*
 * The PHP side of scripts/ci/compare-tool-output.sh (PHP exists only in Docker, so the script runs this there).
 *
 *   php tool-output.php exports <head-root> <exports-dir>
 *       write the artisan export of every mini app under <head-root>/tests/Fixtures/Apps
 *   php tool-output.php run <inputs-root> <exports-dir> <result-dir>
 *       run the application behind bin/peak-sim of the tree in the current directory on the fixture app and on every
 *       mini app of <inputs-root>, once per format, and keep standard output and the exit status of each run. All runs
 *       share this process: an error that ends PHP itself ends them all, and nothing is compared
 *   php tool-output.php diff <base-result-dir> <head-result-dir> <difference-file>
 *       compare the two result directories byte by byte and print what differs; write to <difference-file> one line
 *       per app and format that differs (empty when none does), which is what scripts/ci/expected-diff.sh takes
 *
 * Exit status of diff: 0 identical, 1 different, 2 the comparison could not be made.
 */

use PeakSim\Cli\Application;
use PeakSim\Tests\Support\MiniAppCase;
use PeakSim\Tests\Support\MiniAppExport;

const FIXTURE_APP = 'fixtures/laravel-app';
const MINI_APPS = 'tests/Fixtures/Apps';
const FORMATS = ['json', 'table'];
const SHOWN = 40;
const VALUE_WIDTH = 120;

function giveUp(string $message): never
{
    fwrite(STDERR, "tool-output: {$message}\n");
    echo "could not compare: {$message}\n";
    exit(2);
}

function contents(string $file): string
{
    $text = is_file($file) ? file_get_contents($file) : false;
    if ($text === false) {
        giveUp('missing result file ' . basename(dirname($file)) . '/' . basename($file));
    }

    return $text;
}

function writeExports(string $headRoot, string $exportsDir): void
{
    require $headRoot . '/vendor/autoload.php';
    $cases = MiniAppCase::discover($headRoot . '/' . MINI_APPS);
    if ($cases === []) {
        giveUp('no mini apps found under ' . MINI_APPS);
    }
    foreach ($cases as $case) {
        MiniAppExport::writeTo($case->export(), $exportsDir . '/' . $case->name);
    }
    fwrite(STDERR, 'tool-output: exported ' . count($cases) . " mini apps\n");
}

function runTool(string $inputs, string $exportsDir, string $resultDir): void
{
    $apps = [FIXTURE_APP => [$inputs . '/' . FIXTURE_APP, $inputs . '/fixtures/artisan-export']];
    $names = array_values(array_diff(scandir($exportsDir) ?: [], ['.', '..']));
    sort($names, SORT_STRING);
    foreach ($names as $name) {
        $apps[MINI_APPS . '/' . $name] = [$inputs . '/' . MINI_APPS . '/' . $name, $exportsDir . '/' . $name];
    }

    // As bin/peak-sim sets it: warnings must never end up in a report.
    ini_set('display_errors', 'stderr');
    // What a package prints while the autoloader loads it belongs to the output of every run.
    ob_start();
    require getcwd() . '/vendor/autoload.php';
    $loading = (string) ob_get_clean();
    foreach ($apps as $label => [$app, $export]) {
        $dir = $resultDir . '/' . str_replace('/', '__', $label);
        if (!is_dir($dir) && !mkdir($dir, 0777, true)) {
            giveUp('cannot create a result directory');
        }
        foreach (FORMATS as $format) {
            $output = fopen('php://output', 'w');
            $errors = fopen("{$dir}/{$format}.err", 'w');
            if ($output === false || $errors === false) {
                giveUp('cannot open the streams of a run');
            }
            // The report goes through the output buffer, so that anything printed on the way is kept with it.
            ob_start();
            $status = (new Application())->run(
                ['peak-sim', 'analyze', $app, "--export-dir={$export}", "--format={$format}"],
                $output,
                $errors,
            );
            file_put_contents("{$dir}/{$format}.out", $loading . ob_get_clean());
            file_put_contents("{$dir}/{$format}.exit", (string) $status);
            fclose($output);
            fclose($errors);
        }
    }
    file_put_contents($resultDir . '/apps.txt', implode("\n", array_keys($apps)) . "\n");
    fwrite(STDERR, 'tool-output: analysed ' . count($apps) . " apps\n");
}

function shorten(mixed $value): string
{
    $text = is_string($value) ? $value : (string) json_encode($value, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);

    return strlen($text) > VALUE_WIDTH ? substr($text, 0, VALUE_WIDTH) . '...' : $text;
}

/** @return list<array{0: string, 1: mixed, 2: mixed}> field path, base value, head value */
function walk(mixed $base, mixed $head, string $path): array
{
    if (is_array($base) && is_array($head)) {
        $found = [];
        foreach (array_unique(array_merge(array_keys($base), array_keys($head))) as $key) {
            $at = $path === '' ? (string) $key : "{$path}.{$key}";
            if (!array_key_exists($key, $base)) {
                $found[] = [$at, '(absent)', $head[$key]];
            } elseif (!array_key_exists($key, $head)) {
                $found[] = [$at, $base[$key], '(absent)'];
            } else {
                array_push($found, ...walk($base[$key], $head[$key], $at));
            }
        }

        return $found;
    }

    return $base === $head ? [] : [[$path, $base, $head]];
}

/** @return array<string, mixed> the routes of a report, keyed by what names a route, so that one added route shifts nothing */
function byRoute(array $report, string $section): array
{
    $routes = [];
    foreach ($report[$section] ?? [] as $route) {
        $key = implode('|', $route['methods'] ?? []) . ' ' . ($route['route'] ?? '?') . ' ' . ($route['action'] ?? '');
        for ($unique = $key, $n = 2; isset($routes[$unique]); $n++) {
            $unique = "{$key} #{$n}";
        }
        $routes[$unique] = $route;
    }

    return $routes;
}

/** @return list<array<string, string>> */
function jsonDifferences(string $app, string $base, string $head): array
{
    $a = json_decode($base, true);
    $b = json_decode($head, true);
    $record = static fn (string $route, string $field, mixed $x, mixed $y): array
        => ['app' => $app, 'format' => 'json', 'route' => $route, 'field' => $field, 'base' => shorten($x), 'head' => shorten($y)];
    if (!is_array($a) || !is_array($b)) {
        return [$record('-', '(output is not JSON on one side)', $base, $head)];
    }

    $found = [];
    foreach (['routes', 'skipped'] as $section) {
        $x = byRoute($a, $section);
        $y = byRoute($b, $section);
        foreach (array_unique(array_merge(array_keys($x), array_keys($y))) as $route) {
            if (!isset($x[$route]) || !isset($y[$route])) {
                $found[] = $record($route, "{$section}: route", isset($x[$route]) ? 'present' : 'absent', isset($y[$route]) ? 'present' : 'absent');
                continue;
            }
            foreach (walk($x[$route], $y[$route], '') as [$field, $before, $after]) {
                $found[] = $record($route, $section === 'routes' ? $field : "skipped.{$field}", $before, $after);
            }
        }
        unset($a[$section], $b[$section]);
    }
    foreach (walk($a, $b, '') as [$field, $before, $after]) {
        $found[] = $record('-', $field, $before, $after);
    }

    // The bytes differ but no value does: order or spelling.
    return $found !== [] ? $found : [$record('-', '(bytes only: order or spelling)', strlen($base) . ' bytes', strlen($head) . ' bytes')];
}

/** @return list<array<string, string>> */
function textDifferences(string $app, string $format, string $base, string $head): array
{
    $x = explode("\n", $base);
    $y = explode("\n", $head);
    for ($i = 0, $n = max(count($x), count($y)); $i < $n; $i++) {
        if (($x[$i] ?? null) !== ($y[$i] ?? null)) {
            return [[
                'app' => $app,
                'format' => $format,
                'route' => '-',
                'field' => 'first differing line ' . ($i + 1) . ' (lines ' . count($x) . ' -> ' . count($y) . ')',
                'base' => shorten($x[$i] ?? '(absent)'),
                'head' => shorten($y[$i] ?? '(absent)'),
            ]];
        }
    }

    return [];
}

function difference(string $baseDir, string $headDir, string $differenceFile): never
{
    $list = contents($baseDir . '/apps.txt');
    if ($list !== contents($headDir . '/apps.txt')) {
        giveUp('base and head did not analyse the same apps');
    }
    $apps = array_values(array_filter(explode("\n", $list)));

    $found = [];
    $differing = [];
    $exact = [];
    $bytes = 0;
    foreach ($apps as $app) {
        $id = str_replace('/', '__', $app);
        foreach (FORMATS as $format) {
            $base = contents("{$baseDir}/{$id}/{$format}.out");
            $head = contents("{$headDir}/{$id}/{$format}.out");
            $baseExit = contents("{$baseDir}/{$id}/{$format}.exit");
            $headExit = contents("{$headDir}/{$id}/{$format}.exit");
            // A run that fails on base gives nothing to compare with; two equal failures would prove nothing.
            if ($baseExit !== '0' || $base === '') {
                giveUp("base: {$app} --format={$format} exited {$baseExit}: " . shorten(trim(contents("{$baseDir}/{$id}/{$format}.err"))));
            }
            if ($app === FIXTURE_APP && $format === 'json' && (json_decode($base, true)['routes'] ?? []) === []) {
                giveUp('base: the report of the fixture app has no routes');
            }
            $bytes += strlen($base);
            $here = [];
            // What is shown below is cut and limited; this line pins every byte of both runs.
            if ($headExit !== $baseExit || $base !== $head) {
                $exact[] = json_encode([
                    'app' => $app,
                    'format' => $format,
                    'base_exit' => $baseExit,
                    'head_exit' => $headExit,
                    'base_sha256' => hash('sha256', $base),
                    'head_sha256' => hash('sha256', $head),
                ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR) . "\n";
            }
            if ($headExit !== $baseExit) {
                $here[] = ['app' => $app, 'format' => $format, 'route' => '-', 'field' => 'exit status', 'base' => $baseExit, 'head' => $headExit . ' ' . shorten(trim(contents("{$headDir}/{$id}/{$format}.err")))];
            }
            if ($base !== $head) {
                array_push($here, ...($format === 'json' ? jsonDifferences($app, $base, $head) : textDifferences($app, $format, $base, $head)));
            }
            if ($here !== []) {
                $differing[$app] = true;
                array_push($found, ...$here);
            }
        }
    }

    if (file_put_contents($differenceFile, implode('', $exact)) === false) {
        giveUp('cannot write the file of the difference');
    }

    echo 'apps compared: ' . count($apps) . ' (formats: ' . implode(', ', FORMATS) . "; base output: {$bytes} bytes)\n";
    if ($found === []) {
        echo "apps with differences: 0\n";
        exit(0);
    }
    // The fixture app comes first; one line per difference, the same keys on every line.
    echo 'apps with differences: ' . count($differing) . "\n";
    echo 'differences: ' . count($found) . ' (' . min(SHOWN, count($found)) . " shown)\n\n```jsonl\n";
    foreach (array_slice($found, 0, SHOWN) as $line) {
        echo json_encode($line, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_INVALID_UTF8_SUBSTITUTE) . "\n";
    }
    echo "```\n";
    exit(1);
}

$arguments = array_slice($argv, 2);
match ([$argv[1] ?? '', count($arguments)]) {
    ['exports', 2] => writeExports(...$arguments),
    ['run', 3] => runTool(...$arguments),
    ['diff', 3] => difference(...$arguments),
    default => giveUp('usage: tool-output.php exports|run|diff ...'),
};
