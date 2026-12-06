// The header of the beetlebug site kit in place of the Docusaurus navbar.
// The markup is the one of bb-header.html, rendered on the server. The
// links of this site are in ./site.js. On a narrow screen a menu button
// opens the mobile sidebar of Docusaurus, which has the links of the site
// and the docs sidebar.
import React, {useEffect, useState} from 'react';
import clsx from 'clsx';
import Link from '@docusaurus/Link';
import useBaseUrl from '@docusaurus/useBaseUrl';
import {useLocation} from '@docusaurus/router';
import {useColorMode} from '@docusaurus/theme-common';
import {useNavbarMobileSidebar} from '@docusaurus/theme-common/internal';
import NavbarMobileSidebar from '@theme/Navbar/MobileSidebar';
import IconMenu from '@theme/Icon/Menu';
import {buttonOf, choice} from '../../clientModules/bb-theme';
import {kitSwitch} from './kit';
import site from './site';

function SiteLink({link, pathname}) {
  const current = link.active && new RegExp(link.active).test(pathname) ? 'page' : undefined;
  const cls = clsx(link.keep && 'bb-keep');
  if (link.to) {
    return <Link className={cls || undefined} to={link.to} aria-current={current}>{link.label}</Link>;
  }
  return <a className={cls || undefined} href={link.href} aria-current={current}>{link.label}</a>;
}

export default function Navbar() {
  const {pathname} = useLocation();
  const home = useBaseUrl('/');
  const mobileSidebar = useNavbarMobileSidebar();
  const {setColorMode} = useColorMode();
  // The choice of the kit. It is null on the server, so the button is
  // empty in the HTML, as in bb-header.html.
  const [theme, setTheme] = useState(null);

  // The kit theme button (src/clientModules/bb-theme.js) sends "themechange".
  // Docusaurus then takes the same choice, so code blocks follow it.
  useEffect(() => {
    setTheme(choice());
    const on = (e) => {
      setTheme(e.detail);
      setColorMode(e.detail === 'auto' ? null : e.detail);
    };
    document.addEventListener('themechange', on);
    return () => document.removeEventListener('themechange', on);
  }, [setColorMode]);
  const button = theme ? buttonOf(theme) : {html: ''};

  return (
    // The class navbar is for Docusaurus: the table of contents measures
    // the header by it. The mobile sidebar shows under navbar-sidebar--show.
    <div className={clsx('navbar', 'navbar--fixed-top', 'bb-navbar', mobileSidebar.shown && 'navbar-sidebar--show')}>
      <header className="bb-top">
        <div className="bb-wrap">
          <details className="bb-switch" dangerouslySetInnerHTML={{__html: kitSwitch(site.here)}} />
          <span className="bb-sep">/</span>
          <a className="bb-logo" href={home}><span className="bb-glyph">{site.glyph}</span><span className="bb-logo-name">{site.name}</span></a>
          <nav className="bb-links" aria-label="Site">
            {site.links.map((link) => <SiteLink key={link.label} link={link} pathname={pathname} />)}
            {site.sibs.map((sib) => <a className="bb-sib" key={sib.href} href={sib.href}>{sib.label}</a>)}
            {!mobileSidebar.disabled && (
              <button
                type="button"
                className="bb-sidebar-toggle"
                aria-label="Menu"
                aria-expanded={mobileSidebar.shown}
                onClick={mobileSidebar.toggle}>
                <IconMenu width={22} height={22} />
              </button>
            )}
            <button
              className="bb-theme"
              type="button"
              aria-label={button.label}
              title={button.title}
              dangerouslySetInnerHTML={{__html: button.html}}
            />
          </nav>
        </div>
      </header>
      <div role="presentation" className="navbar-sidebar__backdrop" onClick={mobileSidebar.toggle} />
      <NavbarMobileSidebar />
    </div>
  );
}
