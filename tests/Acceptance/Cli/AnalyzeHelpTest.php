<?php

declare(strict_types=1);

namespace PeakSim\Tests\Acceptance\Cli;

use PeakSim\Name;
use PHPUnit\Framework\Attributes\DataProvider;

/**
 * Asking the `analyze` command for help is not a usage error: it prints the same usage as `--help` does without a
 * command, to standard output, and exits with 0.
 */
final class AnalyzeHelpTest extends CliTestCase
{
    /** @return array<string, array{0: string}> */
    public static function helpFlags(): array
    {
        return [
            'the long flag' => ['--help'],
            'the short flag' => ['-h'],
        ];
    }

    #[DataProvider('helpFlags')]
    public function testAnalyzeWithAHelpFlagPrintsTheUsageAndExitsWithZero(string $flag): void
    {
        $result = $this->peakSim(['analyze', $flag]);

        $this->assertSame(0, $result->exitCode, "stderr:\n{$result->stderr}");
        $this->assertSame('', $result->stderr);
        $this->assertStringContainsString('usage: ' . Name::TOOL_NAME . ' analyze', $result->stdout);
        $this->assertSame($this->peakSim(['--help'])->stdout, $result->stdout, 'the same usage as without a command');
    }
}
