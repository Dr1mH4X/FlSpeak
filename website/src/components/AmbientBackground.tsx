import React from 'react';

/**
 * Architectural side rails with subtle diagonal hairline hatching
 * framing the centered content column on desktop viewports.
 */
export const AmbientBackground: React.FC = () => {
  return (
    <div className="arch-frame-rails" aria-hidden="true">
      <div className="arch-rail arch-rail-left" />
      <div className="arch-rail arch-rail-right" />
    </div>
  );
};
