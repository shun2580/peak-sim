<?php

declare(strict_types=1);

namespace PeakSim\Tests\Unit\Cli;

use PeakSim\Cli\Application;
use PHPUnit\Framework\TestCase;

/**
 * The options the README lists for `peak-sim analyze` and the options the help text prints are the same set.
 * An option added to or removed from only one of the two would leave a reader of the other with a wrong picture.
 */
final class ReadmeOptionsTest extends TestCase
{
    public function testTheReadmeListsEveryOptionOfTheHelpTextAndNoOther(): void
    {
        $helpOptions = self::optionNames(self::helpText());
        $readmeOptions = self::optionNames(self::readmeOptionBlock());

        $this->assertNotSame([], $helpOptions, 'the help text lists no option');
        $this->assertSame(
            $helpOptions,
            $readmeOptions,
            'the options of the README and of the help text differ: update the one that is behind',
        );
    }

    private static function helpText(): string
    {
        $stdout = fopen('php://memory', 'w+');
        $stderr = fopen('php://memory', 'w+');
        self::assertIsResource($stdout);
        self::assertIsResource($stderr);

        $code = (new Application())->run(['peak-sim', 'help'], $stdout, $stderr);
        self::assertSame(0, $code);

        rewind($stdout);
        $text = stream_get_contents($stdout);
        self::assertIsString($text);

        return $text;
    }

    /** The fenced block of the README that starts with the `peak-sim analyze` line. */
    private static function readmeOptionBlock(): string
    {
        $readme = file_get_contents(dirname(__DIR__, 3) . '/README.md');
        self::assertIsString($readme);
        self::assertSame(
            1,
            preg_match('/^```\n(peak-sim analyze <app-root> \[options\]\n.*?)^```$/ms', $readme, $matches),
            'the README has no block that starts with the `peak-sim analyze` line',
        );

        return $matches[1];
    }

    /**
     * The option names of the lines that start an option (two spaces, then the name). A continuation line of an
     * option is indented further, so it is not read as another option.
     *
     * @return list<string>
     */
    private static function optionNames(string $text): array
    {
        preg_match_all('/^ {2}--([a-z][a-z-]*)/m', $text, $matches);
        $names = array_values(array_unique($matches[1]));
        sort($names);

        return $names;
    }
}
