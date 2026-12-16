package de.audi.app.terminalmode;

public interface IContext {
    default de.esolutions.fw.util.commons.job.DispatcherBase getDispatcher() {
        throw new AssertionError("unexpected dispatch");
    }

    default de.audi.app.terminalmode.smartphone.IDSISmartphoneManager getSmartphoneDSIManager() {
        throw new AssertionError("unexpected phone request");
    }

    default INightDayModeHandler getNightDayModeHandler() {
        throw new AssertionError("unexpected design request");
    }
}
