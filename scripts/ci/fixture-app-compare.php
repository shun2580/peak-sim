<?php

declare(strict_types=1);

// The comparison step of scripts/ci/compare-fixture-app.sh (which says what is compared and what is left out).
//
//   php fixture-app-compare.php <record directory> <base commit> <head commit>
//
// Reads committed-export/, before/ and after/ of the record directory, writes summary.md, diff.tsv and difference.jsonl
// there and prints summary.md. Exit status: 0 equal; 1 different between before and after; 2 a record is missing or
// empty, so nothing can be said; 3 the head side is broken by itself (its committed export is not what it exports, or
// its tests did not all pass), which no expected difference can accept.
//
// difference.jsonl is the whole difference, for a caller that fingerprints it: one JSON list per line (check, subject,
// field, before, after), no value cut short, and for every file that differs the SHA-256 of both sides. It names no
// commit, path of this run or time, its lines are sorted, and it is empty when nothing differs.

const MEASURE_KEY = ['route', 'method', 'axis', 'scale', 'attempt'];
const MEASURE_EXCLUDED = ['peak_mem'];
const SHOWN_ROWS_PER_CHECK = 8;
const SHOWN_CHARS = 120;

if ($argc !== 4) {
    fwrite(STDERR, "usage: php fixture-app-compare.php <record directory> <base commit> <head commit>\n");
    exit(2);
}
[, $dir, $base, $head] = $argv;

/** @var list<array{string, string, string, mixed, mixed}> $rows check, subject, field, before, after */
$rows = [];
/** @var list<array{string, string, string, string, string}> $hashes the files that differ, by their whole content */
$hashes = [];
/** @var array<string, array{string, int}> $checks check => what was compared, differences */
$checks = [];

function unusable(string $why): never
{
    fwrite(STDERR, "fixture-app-compare: $why\n");
    exit(2);
}

function read(string $file): string
{
    $text = @file_get_contents($file);
    if ($text === false) {
        unusable("cannot read $file");
    }

    return $text;
}

function show(mixed $value): string
{
    $text = is_string($value) ? $value : (string) json_encode($value, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    $text = str_replace(["\r", "\n", "\t"], ' ', $text);

    return strlen($text) > SHOWN_CHARS ? substr($text, 0, SHOWN_CHARS) . '...' : $text;
}

/** Names the entries of a list by what they describe, so that one added entry does not shift all that follow. */
function named(array $list): array
{
    if ($list === [] || !array_is_list($list)) {
        return $list;
    }
    $out = [];
    foreach ($list as $item) {
        if (!is_array($item)) {
            return $list;
        }
        $name = match (true) {
            isset($item['uri'], $item['method']) => $item['method'] . ' ' . $item['uri'],
            isset($item['route']) => implode('|', (array) ($item['methods'] ?? [])) . ' ' . $item['route'],
            isset($item['name']) && is_string($item['name']) => $item['name'],
            default => null,
        };
        if ($name === null) {
            return $list;
        }
        for ($key = $name, $i = 2; array_key_exists($key, $out); $i++) {
            $key = "$name#$i";
        }
        $out[$key] = $item;
    }

    return $out;
}

/** @param list<array{list<string>, mixed, mixed}> $found */
function differences(mixed $a, mixed $b, array $path, array &$found): void
{
    if (is_array($a) && is_array($b)) {
        $a = named($a);
        $b = named($b);
        foreach (array_unique([...array_keys($a), ...array_keys($b)]) as $key) {
            if (!array_key_exists($key, $a) || !array_key_exists($key, $b)) {
                $found[] = [[...$path, (string) $key], array_key_exists($key, $a) ? $a[$key] : '(absent)', array_key_exists($key, $b) ? $b[$key] : '(absent)'];
                continue;
            }
            differences($a[$key], $b[$key], [...$path, (string) $key], $found);
        }

        return;
    }
    if ($a !== $b) {
        $found[] = [$path, $a, $b];
    }
}

/** Compares two texts byte for byte and says where they differ. */
function compareText(string $check, string $subject, string $a, string $b, array &$rows): void
{
    if ($a === $b) {
        return;
    }
    $x = json_decode($a, true);
    $y = json_decode($b, true);
    if (is_array($x) && is_array($y)) {
        $found = [];
        differences($x, $y, [], $found);
        foreach ($found as [$path, $before, $after]) {
            // The route (in the analysis: routes/<route>/..., in the route list: <route>/...) is the subject.
            if (($path[0] ?? '') === 'routes' && count($path) > 1) {
                $rows[] = [$check, "$subject: " . $path[1], implode('.', array_slice($path, 2)), $before, $after];
            } else {
                $rows[] = [$check, $subject, implode('.', $path), $before, $after];
            }
        }
        if ($found === []) {
            $rows[] = [$check, $subject, '(order or formatting only)', strlen($a) . ' bytes', strlen($b) . ' bytes'];
        }

        return;
    }
    $left = explode("\n", $a);
    $right = explode("\n", $b);
    for ($i = 0; ($left[$i] ?? null) === ($right[$i] ?? null); $i++) {
    }
    $rows[] = [$check, $subject, 'first differing line ' . ($i + 1), $left[$i] ?? '(end)', $right[$i] ?? '(end)'];
}

/** @return array<string, string> relative path => content */
function tree(string $root): array
{
    if (!is_dir($root)) {
        unusable("$root is not a directory");
    }
    $files = [];
    foreach (new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS)) as $file) {
        $files[substr($file->getPathname(), strlen($root) + 1)] = read($file->getPathname());
    }
    if ($files === []) {
        unusable("$root holds no file");
    }
    ksort($files);

    return $files;
}

/** @return list<array{string, string, string, string, string}> the files that differ, by their whole content */
function fingerprints(string $check, array $a, array $b): array
{
    $out = [];
    foreach (array_unique([...array_keys($a), ...array_keys($b)]) as $name) {
        if (($a[$name] ?? null) !== ($b[$name] ?? null)) {
            $out[] = [$check, $name, 'sha256', isset($a[$name]) ? hash('sha256', $a[$name]) : '(absent)', isset($b[$name]) ? hash('sha256', $b[$name]) : '(absent)'];
        }
    }

    return $out;
}

function compareTrees(string $check, array $a, array $b, array &$rows): int
{
    $names = array_unique([...array_keys($a), ...array_keys($b)]);
    foreach ($names as $name) {
        if (!isset($a[$name]) || !isset($b[$name])) {
            $rows[] = [$check, $name, 'file', isset($a[$name]) ? 'present' : '(absent)', isset($b[$name]) ? 'present' : '(absent)'];
            continue;
        }
        compareText($check, $name, $a[$name], $b[$name], $rows);
    }

    return count($names);
}

/** Compares two maps of subject => fields. */
function compareMaps(string $check, array $a, array $b, array &$rows): void
{
    foreach (array_unique([...array_keys($a), ...array_keys($b)]) as $subject) {
        if (!isset($a[$subject]) || !isset($b[$subject])) {
            $rows[] = [$check, (string) $subject, 'record', isset($a[$subject]) ? 'present' : '(absent)', isset($b[$subject]) ? 'present' : '(absent)'];
            continue;
        }
        foreach (array_unique([...array_keys($a[$subject]), ...array_keys($b[$subject])]) as $field) {
            $before = array_key_exists($field, $a[$subject]) ? $a[$subject][$field] : '(absent)';
            $after = array_key_exists($field, $b[$subject]) ? $b[$subject][$field] : '(absent)';
            if ($before !== $after) {
                $rows[] = [$check, (string) $subject, (string) $field, $before, $after];
            }
        }
    }
}

/** @return array{array<string, array{status: string, assertions: string}>, array<string, int>} */
function testResults(string $file): array
{
    $xml = simplexml_load_string(read($file));
    if ($xml === false) {
        unusable("$file is not XML");
    }
    $tests = [];
    $totals = ['tests' => 0, 'assertions' => 0, 'not passed' => 0];
    foreach ($xml->xpath('//testcase') as $case) {
        $status = isset($case->failure) ? 'failure' : (isset($case->error) ? 'error' : (isset($case->skipped) ? 'skipped' : 'passed'));
        $tests[$case['class'] . '::' . $case['name']] = ['status' => $status, 'assertions' => (string) $case['assertions']];
        $totals['tests']++;
        $totals['assertions'] += (int) $case['assertions'];
        $totals['not passed'] += $status === 'passed' ? 0 : 1;
    }
    if ($tests === []) {
        unusable("$file holds no test");
    }

    return [$tests, $totals];
}

/** The query figures of the test log: "[measure]" lines without their memory figure, and "[growth]" lines but memory. */
function logLines(string $file): array
{
    $text = (string) preg_replace('/\x1b\[[0-9;]*m/', '', read($file));
    preg_match_all('/\[(?:measure|growth)\] [^\r\n]*/', $text, $matches);
    $out = [];
    $measured = 0;
    foreach ($matches[0] as $line) {
        if (str_starts_with($line, '[growth] memory') || str_starts_with($line, '[growth] bytes_per_row')) {
            continue;
        }
        $line = rtrim((string) preg_replace('/ memory_bytes=\d+/', '', $line));
        if (preg_match('/^(\[measure\] .*?) queries=(\d+)(.*)$/', $line, $m)) {
            [$subject, $fields] = [$m[1] . $m[3], ['queries' => $m[2]]];
            $measured++;
        } elseif (preg_match('/^(\[growth\] .*?) (values=.*)$/', $line, $m)) {
            [$subject, $fields] = [$m[1], ['series' => $m[2]]];
        } else {
            [$subject, $fields] = [$line, ['line' => 'present']];
        }
        for ($key = $subject, $i = 2; isset($out[$key]); $i++) {
            $key = "$subject #$i";
        }
        $out[$key] = $fields;
    }
    if ($measured === 0) {
        unusable("$file holds no [measure] line with a query count");
    }

    return $out;
}

function attempts(string $file): array
{
    $out = [];
    foreach (explode("\n", trim(read($file))) as $line) {
        $record = json_decode($line, true);
        if (!is_array($record)) {
            unusable("$file holds a line that is not a record");
        }
        $key = implode(' ', array_map(static fn (string $f): string => "$f=" . ($record[$f] ?? '?'), MEASURE_KEY));
        if (isset($out[$key])) {
            unusable("$file holds two records of $key");
        }
        $out[$key] = array_diff_key($record, array_flip([...MEASURE_KEY, ...MEASURE_EXCLUDED]));
    }

    return $out;
}

$count = static function (string $check, string $compared, int $from) use (&$rows, &$checks): void {
    $checks[$check] = [$compared, count($rows) - $from];
};

// 1. The export, and what the tool says about it.
$committed = tree("$dir/committed-export");
$exportBefore = tree("$dir/before/export");
$exportAfter = tree("$dir/after/export");

$from = count($rows);
$n = compareTrees('export: committed vs re-exported after', $committed, $exportAfter, $rows);
$count('export: committed vs re-exported after', "$n files", $from);
$hashes = [...$hashes, ...fingerprints('export: committed vs re-exported after', $committed, $exportAfter)];

$from = count($rows);
$n = compareTrees('export: before vs after', $exportBefore, $exportAfter, $rows);
$count('export: before vs after', "$n files", $from);
$hashes = [...$hashes, ...fingerprints('export: before vs after', $exportBefore, $exportAfter)];

$from = count($rows);
foreach (['json', 'table'] as $format) {
    $a = read("$dir/before/analyze.$format");
    if ($a === '') {
        unusable("the analysis ($format) of the 'before' export is empty");
    }
    $b = read("$dir/after/analyze.$format");
    compareText('analysis: before vs after', $format, $a, $b, $rows);
    $hashes = [...$hashes, ...fingerprints('analysis: before vs after', [$format => $a], [$format => $b])];
}
$count('analysis: before vs after', 'json and table, byte for byte', $from);

// 2. The tests of the verification app.
[$testsBefore, $totalsBefore] = testResults("$dir/before/junit.xml");
[$testsAfter, $totalsAfter] = testResults("$dir/after/junit.xml");
$from = count($rows);
$exitBefore = trim(read("$dir/before/test_exit"));
$exitAfter = trim(read("$dir/after/test_exit"));
if ($exitBefore !== '0' || $exitAfter !== '0') {
    $rows[] = ['tests', 'php artisan test', 'exit status', $exitBefore, $exitAfter];
}
if ($totalsBefore['not passed'] + $totalsAfter['not passed'] > 0) {
    $rows[] = ['tests', 'php artisan test', 'failed, errored or skipped', (string) $totalsBefore['not passed'], (string) $totalsAfter['not passed']];
}
compareMaps('tests', $testsBefore, $testsAfter, $rows);
$count('tests', sprintf(
    '%d / %d tests, %d / %d assertions (before / after)',
    $totalsBefore['tests'],
    $totalsAfter['tests'],
    $totalsBefore['assertions'],
    $totalsAfter['assertions'],
), $from);

$linesBefore = logLines("$dir/before/test.log");
$linesAfter = logLines("$dir/after/test.log");
$from = count($rows);
compareMaps('test query counts', $linesBefore, $linesAfter, $rows);
$count('test query counts', sprintf('%d / %d lines', count($linesBefore), count($linesAfter)), $from);

// 3. The runtime measurement.
$measureBefore = attempts("$dir/before/measure/attempts.jsonl");
$measureAfter = attempts("$dir/after/measure/attempts.jsonl");
$from = count($rows);
compareMaps('runtime measurement', $measureBefore, $measureAfter, $rows);
$count('runtime measurement', sprintf('%d / %d records, every field but %s', count($measureBefore), count($measureAfter), implode(', ', MEASURE_EXCLUDED)), $from);

$headBroken = [];
if ($checks['export: committed vs re-exported after'][1] > 0) {
    $headBroken[] = 'the committed export is not what the head side exports';
}
if ($exitAfter !== '0' || $totalsAfter['not passed'] > 0) {
    $headBroken[] = 'the tests of the head side did not all pass';
}

$result = $headBroken !== [] ? 'head broken' : ($rows === [] ? 'equal' : 'different');
$cell = static fn (string $s): string => str_replace('|', '\\|', $s);
$md = "## fixture app dependency comparison: $result\n\nresult: $result\nbase: $base\nhead: $head\n";
$md .= 'before: ' . trim(read("$dir/before/version.log")) . "\n";
$md .= 'after: ' . trim(read("$dir/after/version.log")) . "\n\n";
if ($headBroken !== []) {
    $md .= 'Not acceptable as an expected difference: ' . implode('; ', $headBroken) . ".\n\n";
}
$md .= "| check | compared | differences |\n| --- | --- | ---: |\n";
foreach ($checks as $check => [$compared, $n]) {
    $md .= "| $check | $compared | $n |\n";
}
if ($rows !== []) {
    $md .= "\n| check | subject | field | before | after |\n| --- | --- | --- | --- | --- |\n";
    $shown = [];
    foreach ($rows as $row) { // a few of every check, so that no check is pushed out of sight by another
        if (($shown[$row[0]] = ($shown[$row[0]] ?? 0) + 1) <= SHOWN_ROWS_PER_CHECK) {
            $md .= '| ' . implode(' | ', array_map(static fn (mixed $v): string => $cell(show($v)), $row)) . " |\n";
        }
    }
    $hidden = array_sum(array_map(static fn (int $n): int => max(0, $n - SHOWN_ROWS_PER_CHECK), $shown));
    if ($hidden > 0) {
        $md .= "\n$hidden more differences are in diff.tsv.\n";
    }
}
$tsv = "check\tsubject\tfield\tbefore\tafter\n";
foreach ($rows as $row) {
    $tsv .= implode("\t", array_map(show(...), $row)) . "\n";
}
$lines = array_map(
    static fn (array $row): string => json_encode($row, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_PRESERVE_ZERO_FRACTION) . "\n",
    [...$rows, ...$hashes],
);
sort($lines, SORT_STRING);
if (
    file_put_contents("$dir/summary.md", $md) === false
    || file_put_contents("$dir/diff.tsv", $tsv) === false
    || file_put_contents("$dir/difference.jsonl", implode('', $lines)) === false
) {
    unusable('cannot write the summary');
}
echo $md;
exit($headBroken !== [] ? 3 : ($rows === [] ? 0 : 1));
