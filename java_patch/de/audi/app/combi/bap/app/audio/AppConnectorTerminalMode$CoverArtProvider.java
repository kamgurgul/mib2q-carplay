package de.audi.app.combi.bap.app.audio;

import de.audi.app.combi.bap.app.kombipictures.IPictureProvider;
import java.util.HashMap;
import java.util.Map;
import org.dsi.ifc.global.ResourceLocator;

class AppConnectorTerminalMode$CoverArtProvider implements IPictureProvider {

    private final Map id2pictureURL;
    private final AppConnectorTerminalMode this$0;

    AppConnectorTerminalMode$CoverArtProvider(AppConnectorTerminalMode outer) {
        this.this$0 = outer;
        this.id2pictureURL = new HashMap();
    }

    boolean isInFocus() {
        return this.this$0.isAudioApplicationInFocus();
    }

    public void requestPicture(long entryID) {
        this.requestPicture(entryID, 255);
    }

    public void requestPicture(long entryID, int sourceType) {
        ResourceLocator rl;
        synchronized (this.id2pictureURL) {
            rl = (ResourceLocator) this.id2pictureURL.get(new Long(entryID));
        }
        if (rl != null) {
            this.this$0.getCombiModule()
                .getPictureManager()
                .responseCoverArt(entryID, sourceType, rl, false);
        }
    }

    public void addToMapping(long entryID, ResourceLocator rl) {
        synchronized (this.id2pictureURL) {
            this.id2pictureURL.put(new Long(entryID), rl);
        }
    }

    public boolean hasPicture(long entryID) {
        synchronized (this.id2pictureURL) {
            return this.id2pictureURL.get(new Long(entryID)) != null;
        }
    }

    public void clearMapping() {
        synchronized (this.id2pictureURL) {
            this.id2pictureURL.clear();
        }
    }
}
