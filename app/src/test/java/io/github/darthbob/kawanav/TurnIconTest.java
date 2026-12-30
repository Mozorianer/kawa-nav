package io.github.darthbob.kawanav;

import static org.junit.Assert.assertEquals;

import org.junit.Test;

/** The phone's arrow goes to the side the dash's turn id names. */
public class TurnIconTest {
    @Test
    public void sidesAreTheDashs() {
        for (Instructions.Kind k : new Instructions.Kind[]{Instructions.Kind.TURN, Instructions.Kind.SHARP,
                Instructions.Kind.SLIGHT, Instructions.Kind.U_TURN, Instructions.Kind.KEEP, Instructions.Kind.RAMP,
                Instructions.Kind.EXIT, Instructions.Kind.MERGE}) {
            for (int side : new int[]{-1, 1}) assertEquals(k + " " + side, side, TurnIcon.side(Instructions.turnId(k, side)));
        }
    }
}
