<?php

declare(strict_types=1);

namespace PeakSim\Tests\Unit\Cli;

use PeakSim\Cli\Arguments;
use PeakSim\Cli\Command;
use PHPUnit\Framework\TestCase;

/**
 * What the command line reader hands on when the user says little, and when a value looks like more syntax.
 * A default that moved, or a value cut at its own "=", would answer a question the user did not ask.
 */
final class ArgumentsTest extends TestCase
{
    public function testOnlyAnAppRootLeavesEveryOptionAtItsDefault(): void
    {
        $command = Arguments::parse(['analyze', 'app']);

        $this->assertSame('app', $command->appRoot);
        $this->assertNull($command->artisanCommand);
        $this->assertNull($command->exportDir);
        $this->assertSame(Command::FORMAT_TABLE, $command->format);
        $this->assertNull($command->route);
        $this->assertSame(20, $command->maxDepth);
        $this->assertFalse($command->stats);
        $this->assertNull($command->memoryLimit);
    }

    public function testAValueIsSplitAtTheFirstEqualsSignOnly(): void
    {
        $command = Arguments::parse(['analyze', 'app', '--artisan-command=php -d display_errors=0 artisan']);

        $this->assertSame('php -d display_errors=0 artisan', $command->artisanCommand);
    }

    public function testTheWordHelpAsksForHelpOnlyInFirstPlace(): void
    {
        $this->assertTrue(Arguments::isHelp(['help']));
        $this->assertFalse(Arguments::isHelp(['analyze', 'help']));
        $this->assertFalse(Arguments::isHelp([]));
    }
}
