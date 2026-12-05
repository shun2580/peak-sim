<?php

declare(strict_types=1);

namespace PeakSim\Tests\Unit\Trial;

use PHPUnit\Framework\TestCase;

final class TrialFailureTest extends TestCase
{
    public function testThisProbeAlwaysFails(): void
    {
        self::fail('A probe of the required checks: this test always fails.');
    }
}
